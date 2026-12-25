# ══════════════════════════════════════════════════════════════════════════════
# 100_server_blocks.R
# ══════════════════════════════════════════════════════════════════════════════
#
# Blocs réactifs de protegR2_server() extraits en fonctions à dépendances
# EXPLICITES (Phase D.3). Chacune installe un ou plusieurs observer(s) dans le
# domaine réactif courant (patron Shiny standard) et est appelée depuis
# protegR2_server(). But : garder protegR2_server() comme un orchestrateur mince.
#
# Convention : pas de capture implicite par closure — toutes les dépendances
# (input/output/session, config_global, tr, reactiveVals, fonctions du projet…)
# sont passées en arguments.
# ══════════════════════════════════════════════════════════════════════════════


#' Observer de déconnexion (bouton logout)
#'
#' Le bouton "Déconnexion" est rendu dans output$main_ui quand l'utilisateur est
#' connecté (Shiny reconnaît les inputs créés dynamiquement par renderUI).
#' `perform_logout()` supprime la session serveur + le cookie, déconnecte les
#' sessions concurrentes du même user, et remet user_auth/auth_status à l'état
#' déconnecté. `just_logged_out(TRUE)` bloque l'auto-login immédiat après logout.
#'
#' @param input,session Contexte Shiny.
#' @param just_logged_out reactiveVal — flag anti-reconnexion après logout.
#'
#' @importFrom shiny observeEvent
#' @noRd
server_logout <- function(input, session, just_logged_out) {
  observeEvent(input$logout, {
    just_logged_out(TRUE)
    perform_logout(session = session)
  })
}


#' Observer de changement de langue
#'
#' observeEvent (et non observe) : on réagit uniquement quand l'utilisateur change
#' la langue, sans forcer de "non-traduction" au démarrage. Met à jour le
#' reactiveVal session$userData$idioma, que la closure tr() relit à chaque appel.
#'
#' @param input,session Contexte Shiny.
#'
#' @importFrom shiny observeEvent
#' @noRd
server_language <- function(input, session) {
  observeEvent(input$select_idioma, {
    session$userData$idioma(input$select_idioma)
  })
}


#' Observer de récupération de l'IP client
#'
#' observe() : dépendance réactive implicite sur session$clientData$url_hostname.
#' req() garde contre l'appel prématuré (url_hostname NULL pendant les premières
#' millisecondes de chargement). fetch_client_ip() envoie un message JS pour
#' récupérer l'IP réelle du client.
#'
#' @param session Contexte Shiny.
#'
#' @importFrom shiny observe req
#' @noRd
server_client_ip <- function(session) {
  observe({
    req(session$clientData$url_hostname)
    fetch_client_ip(session)
  })
}


#' Observer de connexion (login manuel)
#'
#' Le bloc principal du serveur. Ordre des vérifications (intentionnel) :
#'   1. verrou brute force (sans appel réseau) ; 2. champs non vides ;
#'   3. lecture users_auth FRAÎCHE (pas le cache — sécurité) ; 4. username unique ;
#'   5. compte actif ; 6. expiration ; 7. bcrypt (en dernier, ~100ms) ; 8. host
#'   restreint. Puis : perform_login() crée la session, cookie_validator_delete()
#'   invalide les autres sessions du user (except = nouveau token), et
#'   user_auth()/auth_status("in") basculent vers l'app.
#'
#' Toutes les dépendances sont passées explicitement (aucune capture par closure).
#' `sessions` (suivi des sessions Shiny) reste un global du projet.
#'
#' @param input,session Contexte Shiny.
#' @param config_global Configuration globale (backend, users, sécurité).
#' @param tr Fonction de traduction.
#' @param login_failures reactiveVal — compteur brute force.
#' @param just_logged_out reactiveVal — flag anti-reconnexion.
#'
#' @importFrom shiny observeEvent
#' @importFrom shinyWidgets sendSweetAlert
#' @importFrom s3db s3readRDS_HL
#' @importFrom dplyr filter
#' @importFrom magrittr %>%
#' @importFrom sodium password_verify
#' @importFrom uuid UUIDgenerate
#' @importFrom rlang %||%
#' @noRd
server_login <- function(input, session, config_global, tr, login_failures, just_logged_out) {
  observeEvent(input$login, {
    just_logged_out(FALSE)

    # ── 1. Vérification du verrou brute force ──────────────────────────────
    # Si l'utilisateur a dépassé le seuil de tentatives, on bloque immédiatement
    # SANS lire S3 — économise une requête réseau et décourage les bots.
    # Le message affiche le temps restant pour que l'UX soit claire.
    failures <- login_failures()
    if (!is.null(failures$locked_until) && Sys.time() < failures$locked_until) {
      secs_remaining <- ceiling(as.numeric(difftime(failures$locked_until, Sys.time(), units = "secs")))
      sendSweetAlert(
        session,
        title = "Oops!",
        text  = sprintf(tr("too_many_attempts"), secs_remaining),
        type  = "error"
      )
      return(NULL)
    }

    # ── 2. Validation des champs non vides ─────────────────────────────────
    # trimws() supprime les espaces en début/fin — évite les username " admin"
    # qui passeraient la validation mais ne correspondraient à aucun utilisateur.
    # Vérification serveur indispensable : on ne fait jamais confiance au client.
    if (trimws(input$username) == "" || trimws(input$password) == "") {
      sendSweetAlert(session, "Oops!", tr("empty_fields"), "error")
      return(NULL)
    }

    # ── 3. Lecture de la base utilisateurs ────────────────────────────────
    # S3/postgres : lecture à chaque tentative (pas de cache) pour que les
    # modifications soient effectives immédiatement sans redémarrer l'app.
    # Local : data.frame déjà en mémoire dans config_global — aucun appel réseau.
    users_info <- if ((config_global$protegR2$user_config_backend %||% "none") == "local") {
      config_global$protegR2$local_users_auth
    } else {
      s3readRDS_HL(object = "config_files/users_auth.rds")
    }

    # ── 4. Vérification de l'existence du username ─────────────────────────
    # trimws() appliqué ici aussi : cohérence avec la validation précédente.
    # nrow() == 1 (et non > 0) : un username doit être unique. Si pour une
    # raison quelconque il y avait un doublon, on refuse aussi.
    #
    # Message GÉNÉRIQUE intentionnel : on ne dit pas si c'est le username ou
    # le password qui est faux — un attaquant ne peut pas ainsi "confirmer"
    # que le username existe. C'est une bonne pratique de sécurité standard.
    valid_user_df <- users_info %>% filter(username == trimws(input$username))
    if (nrow(valid_user_df) != 1) {
      login_failures(increment_failures(failures, config_global))
      sendSweetAlert(session, "Oops!", tr("invalid_credentials"), "error")
      return(NULL)
    }

    valid_user <- as.list(valid_user_df)

    # ── 5. Vérification du compte actif ───────────────────────────────────
    # La colonne "active" dans users_auth.rds peut être mise à FALSE par un admin
    # pour suspendre un utilisateur sans le supprimer.
    # Ici on affiche un message différent de "invalid_credentials" parce qu'on veut
    # que l'utilisateur comprenne qu'il doit contacter son admin — pas qu'il retape.
    if (!valid_user$active) {
      sendSweetAlert(session, "Oops!", tr("inactive_account"), "error")
      return(NULL)
    }

    # ── 6. Vérification de la date d'expiration ───────────────────────────
    # is.na() d'abord : si expire_date est NA, le compte n'expire jamais.
    # L'opérateur && (court-circuit) : si is.na() est TRUE, la 2e condition
    # n'est pas évaluée — évite une comparaison NA < Date qui retournerait NA.
    if (!is.na(valid_user$expire_date) && valid_user$expire_date < Sys.Date()) {
      sendSweetAlert(session, "Oops!", tr("expired_account"), "error")
      return(NULL)
    }

    # ── 7. Vérification bcrypt du mot de passe ────────────────────────────
    # password_verify() de {sodium} compare input$password au hash bcrypt stocké.
    # Le hash bcrypt contient le salt intégré — password_verify() le extrait et
    # refait le hash pour comparer. C'est délibérément lent (~100-300ms) pour
    # rendre le brute force coûteux même si quelqu'un accède directement aux hashes.
    #
    # On met cette vérification EN DERNIER pour ne payer ce coût que si toutes
    # les vérifications précédentes (gratuites) ont passé.
    if (!password_verify(valid_user$hash_password, input$password)) {
      login_failures(increment_failures(failures, config_global))
      sendSweetAlert(session, "Oops!", tr("invalid_credentials"), "error")
      return(NULL)
    }

    # ── 8. Vérification d'accès au host restreint ──────────────────────────
    # Doit être après bcrypt (on ne révèle pas pourquoi on refuse si le mdp
    # est mauvais) et avant user_auth() (on n'ouvre pas la session si refusé).
    if (!check_host_access(valid_user, config_global, session, tr)) return(NULL)

    # ── 9. Login réussi — toutes les vérifications ont passé ──────────────
    # Réinitialisation du compteur d'échecs (nouveau départ propre).
    login_failures(list(count = 0, locked_until = NULL))

    # Génération du token de session : UUID v4 = 122 bits aléatoires.
    # use.time = FALSE → purement aléatoire, sans composante temporelle.
    # Ce token identifie la session côté S3 : session/{token}.rds
    token_value <- UUIDgenerate(use.time = FALSE)

    # session$user et sessions[] sont des mécanismes de suivi des sessions actives.
    # sessions est un environnement global (défini dans global.R) qui liste
    # toutes les sessions Shiny en cours. Utilisé par perform_logout() pour
    # envoyer un message forceDisconnect aux autres sessions du même utilisateur.
    session$user <- input$username
    sessions[[session$token]] <- list(session = session, valid_user_df = valid_user_df)

    # ── Ordre CRITIQUE : créer le nouveau token AVANT d'invalider les anciens ──
    # On crée d'abord la nouvelle session, puis on supprime les précédentes en
    # épargnant explicitement le token tout juste créé (except = token_value).
    #
    # Pourquoi cet ordre (correction race condition au login concurrent) ?
    # L'ordre inverse (supprimer puis créer) ouvrait une fenêtre où l'utilisateur
    # n'avait AUCUNE session valide :
    #   - si le check périodique (~45s) d'une autre de ses sessions tombait dans
    #     cette fenêtre → déconnexion accidentelle ;
    #   - si perform_login() plantait après la suppression → utilisateur verrouillé
    #     sans aucun token.
    # En créant d'abord, il y a toujours au moins une session valide à tout instant.

    # perform_login() centralise :
    #   - La mise à jour de session$userData$user_info (valid_user, token, role)
    #   - La création du fichier de session (S3 / postgres / local)
    #   - L'enregistrement du cookie dans le navigateur
    perform_login(valid_user, token_value, input, session)

    # Suppression des anciens tokens de cet utilisateur, SAUF celui qu'on vient
    # de créer (except = token_value).
    # Effet : invalide ses sessions précédentes (autre appareil/navigateur).
    # C'est le mécanisme "Option B" de détection de session simultanée :
    # la session précédente découvrira au prochain cycle (45s) que son token
    # n'existe plus et se déconnectera automatiquement.
    # `except` est INDISPENSABLE ici : sur S3, perform_login() a déjà écrit
    # session/{userID}__{token_value}.rds, que ce scan retrouverait et
    # supprimerait sans lui.
    # `user_ids` : permet la suppression S3 ciblée par préfixe (correction 0.2).
    cookie_validator_delete(
      input$username, session,
      except   = token_value,
      user_ids = valid_user$userID
    )

    # ── user_auth() : le déclencheur de la bascule login → app ────────────
    # C'est LA ligne qui fait disparaître la page de login et afficher l'app.
    # output$main_ui (renderUI) lit user_auth() — quand il passe de NULL à
    # une valeur, Shiny ré-exécute renderUI et affiche l'application.
    #
    # Pourquoi ici et pas dans perform_login() ?
    # Pour garder perform_login() réutilisable (auto-login, tests, etc.) sans
    # couplage à la structure UI de ce serveur spécifique. La responsabilité
    # de "changer ce qui est affiché" appartient au serveur, pas à une fonction helper.
    session$userData$user_info$user_auth(valid_user$username)
    session$userData$user_info$auth_status("in")   # P4 : rend l'app (pas le splash)
  })
}


#' Observer d'auto-login par cookie
#'
#' observe() sans déclencheur explicite : dépendances réactives implicites sur
#' just_logged_out(), user_auth(), et input$cookies (via cookie_auto_login()).
#' Au démarrage/refresh, tente une reconnexion via le cookie. Si valide : recharge
#' les données user (read_users_auth_cached, cache P5), vérifie l'accès host,
#' prolonge la session (perform_login, même token) et bascule vers l'app. Sinon →
#' auth_status("out"), fiable dès le 1er passage (cf. P4, get_cookie lit l'en-tête HTTP).
#'
#' @param input,session Contexte Shiny.
#' @param config_global Configuration globale.
#' @param tr Fonction de traduction.
#' @param just_logged_out reactiveVal — bloque l'auto-login juste après un logout.
#'
#' @importFrom shiny observe
#' @importFrom dplyr filter
#' @importFrom magrittr %>%
#' @noRd
server_auto_login <- function(input, session, config_global, tr, just_logged_out) {
  observe({
    if (!just_logged_out() && is.null(session$userData$user_info$user_auth())) {

      S3_save_cookie_valid <- cookie_auto_login(input = input, session = session)

      if (!is.null(S3_save_cookie_valid)) {

        # Rechargement des données utilisateur (rôle, dev_access, etc.).
        # read_users_auth_cached() : cache mémoire + TTL (étape 2) → évite un GET
        # S3 à chaque refresh. Path non-critique (utilisateur déjà authentifié) ;
        # le cache reste frais car toute écriture passe par write_users_auth().
        # Mode local géré à l'intérieur (table déjà en mémoire).
        all_users_df  <- read_users_auth_cached(config_global)
        valid_user_df <- all_users_df %>%
          filter(username == S3_save_cookie_valid[[1, "username"]])
        valid_user <- as.list(valid_user_df)

        # Même vérification d'accès qu'au login manuel.
        # Si l'utilisateur n'a plus dev_access (flag retiré par le dev pendant
        # une session active), il sera bloqué au prochain auto-login (refresh).
        # auth_status("out") AVANT le return : sinon on resterait bloqué sur le
        # splash (cookie valide mais accès refusé → on doit montrer le login).
        if (!check_host_access(valid_user, config_global, session, tr)) {
          session$userData$user_info$auth_status("out")
          return(invisible(NULL))
        }

        session$user      <- valid_user$username
        sessions[[session$token]] <- list(session = session, valid_user_df = valid_user_df)

        # On réutilise le token du cookie (pas de nouveau token) — l'auto-login
        # prolonge la session existante, il ne crée pas une nouvelle session.
        perform_login(
          valid_user  = valid_user,
          token_value = S3_save_cookie_valid[[1, "token_value"]],
          input       = input,
          session     = session
        )

        # Même logique qu'au login manuel : déclenche la bascule login → app.
        session$userData$user_info$user_auth(valid_user$username)
        session$userData$user_info$auth_status("in")

      } else {

        # Aucune session valide : pas de cookie, expiré, ou fingerprint différent.
        # Important (P4) : ce NULL est FIABLE dès le premier passage. get_cookie()
        # lit le cookie depuis session$request (en-tête HTTP) tant que
        # input$cookies_ready n'est pas TRUE — or l'en-tête HTTP est présent dès
        # le chargement de la page. Donc NULL = vraiment "non connecté", pas
        # "cookies pas encore reçus" → on peut basculer en "out" sans flash.
        session$userData$user_info$auth_status("out")
      }
    }
  })
}


#' Rendu principal : bascule splash / login / app (renderUI)
#'
#' output$main_ui — le point central de la bascule, piloté par auth_status (P4) :
#'   "checking" → splash (écran de chargement neutre) ;
#'   "out"      → page de login (.login_ui du projet, card centrée) ;
#'   "in"       → bouton logout core + layout complet (.load_modules_UIs du projet).
#' On ne rend JAMAIS l'app avant confirmation serveur du token (frontière sécurité).
#'
#' @param output,session Contexte Shiny.
#' @param tr Fonction de traduction.
#' @param .login_ui Fonction UI de login du projet (capturée via project_fn).
#' @param .load_modules_UIs Fonction layout du projet (capturée via project_fn).
#'
#' @importFrom shiny renderUI tagList div actionButton icon
#' @noRd
server_render_main <- function(output, session, tr, .login_ui, .load_modules_UIs) {
  output$main_ui <- renderUI({

    # ── Bascule splash / login / app pilotée par auth_status (P4) ──────────────
    # 3 états. On ne rend JAMAIS l'app avant confirmation serveur du token
    # (frontière de sécurité) ; le splash neutre couvre la latence de validation
    # et évite que l'utilisateur déjà connecté voie un flash de la page de login.
    status <- session$userData$user_info$auth_status()

    # ── "checking" : auto-login en cours → splash (écran de chargement neutre) ──
    if (identical(status, "checking")) {
      return(protegR2_splash_ui(session$userData$config_global))
    }

    # ── "out" : page de login ──────────────────────────────────────────────────
    # Structure indépendante : card centrée, sans navbar ni sidebar.
    # config_global lu depuis session$userData (capturé au démarrage)
    # pour éviter l'évaluation paresseuse depuis le namespace du package.
    if (identical(status, "out")) {
      return(.login_ui(session$userData$config_global, tr = tr))
    }

    # ── "in" : Application connectée ───────────────────────────────────────────
    #
      # Le bouton logout est géré ici (et non dans le template) car c'est une
      # fonctionnalité core de protegR2 — garantit sa présence quel que soit
      # le layout choisi par l'utilisateur.
      #
      # z-index 9998 : sous le sélecteur de langue (9999), au-dessus du contenu.
      # right: 140px laisse la place au sélecteur de langue (110px + marge).
      tagList(

        div(
          class = "protegr2-logout-fixed",
          style = "position: fixed; top: 10px; right: 140px; z-index: 9998;",
          actionButton(
            "logout",
            label = tagList(icon("right-from-bracket"), tr("logout")),
            class = "btn-outline-secondary btn-sm"
          )
        ),

        # ── Toggle dark/light : PAS de version "fixed" ici (contrairement à logout) ──
        #
        # Pourquoi cette asymétrie avec le bouton logout juste au-dessus ?
        #   logout est un actionButton = un simple compteur d'événements. En avoir
        #   deux (fixe + header) avec le même inputId est sans danger : les deux
        #   incrémentent input$logout, le serveur réagit pareil.
        #
        #   bslib::input_dark_mode() est un web component à ÉTAT BIDIRECTIONNEL :
        #   il surveille data-bs-theme via un MutationObserver ET réécrit cet
        #   attribut selon son propre état interne. Deux instances avec le même
        #   inputId se BATTENT : cliquer l'une fait réécrire l'autre dans l'état
        #   inverse → le thème bascule puis revient aussitôt, et deux écritures
        #   backend de valeurs opposées sont émises. Inutilisable en double.
        #
        # Conséquence : le toggle est rendu UNE SEULE FOIS, dans le header du
        # template (R/ du projet), à côté de lang_dropdown et logout. L'observer
        # serveur ci-dessous écoute input$dark_mode_toggle quel que soit l'endroit
        # où le widget est placé — protegR2_ui() n'a donc rien à rendre ici.
        # Un template personnalisé qui veut le dark mode doit ajouter lui-même
        # bslib::input_dark_mode(id = "dark_mode_toggle") à son header.

        # Layout complet retourné par le template R/ du projet.
        # Peut être navset_pill_list(), page_navbar(), page_fillable(), etc.
        .load_modules_UIs(session, tr)

      )
  })
}


#' Observer de sauvegarde de la page active dans l'URL
#'
#' À chaque navigation (input$nav_tab), écrit `?page=<panel>` dans l'URL
#' (mode "push" → le bouton "précédent" du navigateur fonctionne), pour restaurer
#' la page au refresh ou après un auto-login. `req(user_auth())` : uniquement si
#' l'utilisateur est connecté (sur la page de login, input$nav_tab n'existe pas).
#'
#' @param input,session Contexte Shiny.
#'
#' @importFrom shiny observeEvent req updateQueryString
#' @noRd
server_url_restore <- function(input, session) {
  observeEvent(input$nav_tab, {
    req(session$userData$user_info$user_auth())
    updateQueryString(
      paste0("?page=", input$nav_tab),
      mode    = "push",
      session = session
    )
  })
}


#' Observers du mode dark/light (restauration au login + bascule au toggle)
#'
#' Deux observers travaillant de concert autour de session$userData$dark_mode_applied
#' (source de vérité serveur) et session$userData$dark_mode_ready (guard anti-écrasement) :
#'
#'   1. Restauration au login — observeEvent(user_auth(), ignoreNULL = TRUE) : lit la
#'      préférence sauvegardée (get_user_config), puis dans onFlushed (une fois le
#'      template rendu) pose data-bs-theme via sendCustomMessage, synchronise l'icône
#'      du bouton, et déverrouille le toggle (dark_mode_ready = TRUE).
#'   2. Bascule au clic — observeEvent(input$dark_mode_toggle, ignoreInit = TRUE) :
#'      calcule le mode inverse du mode courant, l'applique côté client, bascule l'icône,
#'      et persiste la préférence dans config_user (si backend s3/postgres).
#'
#' La bascule est 100% côté client via l'attribut data-bs-theme (aucun
#' session$setCurrentTheme) → pas de conflit avec les modals Bootstrap.
#'
#' @param input,session Contexte Shiny.
#' @param config_global Configuration globale (flag light_dark, backend config_user).
#'
#' @importFrom shiny observeEvent req icon updateActionButton
#' @importFrom rlang %||%
#' @noRd
server_theme <- function(input, session, config_global) {

  # ── Restauration du mode dark/light au login ──────────────────────────────
  #
  # Se déclenche quand user_auth() passe de NULL à une valeur (login manuel
  # ou auto-login). ignoreNULL = TRUE garantit qu'il ne s'exécute pas au
  # démarrage ni au logout.
  #
  # Pourquoi onFlushed() ?
  #   observeEvent s'exécute AVANT renderUI dans un même flush. Le handler JS
  #   'set_data_bs_theme' existe dès le chargement de la page (déclaré dans
  #   protegR2_ui), donc on peut l'appeler immédiatement — mais on attend quand
  #   même le flush pour que le template soit rendu et que le bouton toggle soit
  #   present dans le DOM avant l'updateActionButton().
  #
  # Flux :
  #   1. user_auth() change → observeEvent s'exécute
  #   2. get_user_config() lit la préférence (avant onFlushed — évite une
  #      lecture réseau dans le callback)
  #   3. Shiny flush → renderUI rend le template (bouton toggle visible)
  #   4. onFlushed → sendCustomMessage pose data-bs-theme + updateActionButton
  #   5. dark_mode_ready = TRUE → le toggle observer est déverrouillé
  observeEvent(session$userData$user_info$user_auth(), ignoreNULL = TRUE, {
    req(isTRUE(config_global$protegR2$light_dark))

    # Lire AVANT le onFlushed — lecture réseau (S3/postgres) à éviter dans le callback.
    mode <- get_user_config(session)$protegr2$dark_mode %||% "dark"

    session$onFlushed(function() {

      # Poser data-bs-theme sur <html> — le CSS de theme_avn s'adapte instantanément,
      # sans rechargement de feuille CSS ni setCurrentTheme().
      session$sendCustomMessage("set_data_bs_theme", mode)

      # Synchroniser l'icône du bouton toggle avec le mode restauré.
      # Convention : l'icône représente l'ACTION à venir, pas l'état courant.
      #   mode sombre → circle-half-stroke (« cliquer pour passer en clair »)
      #   mode clair  → moon               (« cliquer pour passer en sombre »)
      updateActionButton(
        session, "dark_mode_toggle",
        icon = if (mode == "dark") icon("circle-half-stroke") else icon("moon")
      )

      # Mémoriser le mode courant côté serveur — source de vérité pour le toggle.
      session$userData$dark_mode_applied <- mode
      # Libérer le toggle observer maintenant que la restauration est terminée.
      session$userData$dark_mode_ready <- TRUE

    }, once = TRUE)
  })


  # ── Bascule du mode dark/light au clic du toggle ─────────────────────────
  #
  # Le toggle est un simple actionButton : input$dark_mode_toggle est un COMPTEUR
  # de clics (entier croissant), PAS la valeur "dark"/"light". Le mode courant
  # est mémorisé dans session$userData$dark_mode_applied (source de vérité) ;
  # chaque clic calcule simplement l'inverse.
  #
  # ignoreInit = TRUE : évite un clic fantôme au rendu initial du bouton.
  # Pas besoin de onFlushed() : le template est déjà rendu quand l'utilisateur clique.
  #
  # Flux :
  #   1. clic → input$dark_mode_toggle s'incrémente
  #   2. on calcule le mode inverse du mode courant
  #   3. sendCustomMessage pose data-bs-theme → CSS s'adapte instantanément
  #   4. updateActionButton() bascule l'icône
  #   5. la préférence est persistée dans config_user (S3 ou postgres)
  observeEvent(input$dark_mode_toggle, ignoreInit = TRUE, {
    # Guard : ne rien faire pendant la fenêtre de restauration au login.
    # dark_mode_ready passe à TRUE à la fin du onFlushed (voir bloc ci-dessus).
    req(isTRUE(session$userData$dark_mode_ready))
    req(session$userData$user_info$user_auth())
    req(isTRUE(config_global$protegR2$light_dark))

    # Mode inverse de l'état courant. Défaut "dark" si jamais initialisé.
    current <- session$userData$dark_mode_applied %||% "dark"
    mode    <- if (current == "dark") "light" else "dark"
    session$userData$dark_mode_applied <- mode

    # Changer l'attribut data-bs-theme sur <html> — la feuille CSS theme_avn
    # est déjà chargée et réagit instantanément. Aucun swap de fichier CSS,
    # aucun conflit avec les modals, aucune limite de version Bootstrap.
    session$sendCustomMessage("set_data_bs_theme", mode)

    # Basculer l'icône : représente l'ACTION à venir, pas l'état courant.
    #   mode dark  → circle-half-stroke (« cliquer pour passer en clair »)
    #   mode light → moon               (« cliquer pour passer en sombre »)
    updateActionButton(
      session, "dark_mode_toggle",
      icon = if (mode == "dark") icon("circle-half-stroke") else icon("moon")
    )

    # Persister la préférence dans config_user (seulement si backend configuré).
    # Un clic = exactement un passage ici (compteur), donc une seule écriture.
    if ((config_global$protegR2$user_config_backend %||% "none") %in% c("s3", "postgres")) {
      cfg <- get_user_config(session) %||% list()
      if (is.null(cfg$protegr2)) cfg$protegr2 <- list()
      cfg$protegr2$dark_mode <- mode
      set_user_config(cfg, session)
    }
  })
}


#' Observers de maintien et de contrôle de la session (2 observers)
#'
#' Regroupe les deux mécanismes périodiques qui gardent la session cohérente.
#' Le branchement backend (postgres/local/S3) est délégué aux helpers de modèle
#' session_is_valid() / session_token_exists() (model_session.R) — ces deux
#' fonctions installent des timers (throttle/invalidateLater) donc restent dans
#' l'observer, mais la logique de stockage testable en est sortie.
#'
#'   1. Refresh d'activité — observeEvent throttlé sur TOUS les inputs : tant que
#'      l'utilisateur interagit, prolonge l'expiration (cookie_set_user). Si la
#'      session n'est plus valide (session_is_valid FALSE), déconnecte.
#'   2. Contrôle du token toutes les N secondes — observe + invalidateLater :
#'      détecte qu'un autre login a invalidé ce token (Option B) et déconnecte
#'      avec un popup côté client (forceDisconnect).
#'
#' @param input,session Contexte Shiny.
#' @param config_global Configuration globale (seuils de sécurité, backend).
#' @param just_logged_out reactiveVal — bloque l'auto-login pendant la déconnexion.
#'
#' @importFrom shiny observe observeEvent reactive req invalidateLater reactiveValuesToList throttle
#' @importFrom magrittr %>%
#' @importFrom rlang %||%
#' @noRd
server_session_checks <- function(input, session, config_global, just_logged_out) {

  # ── 1. Refresh d'activité (throttlé) ───────────────────────────────────────
  #
  # reactive(reactiveValuesToList(input)) écoute TOUS les inputs. throttle()
  # limite la cadence : au maximum une exécution toutes les cookie_throttle_ms
  # (défaut 240 000 ms = 4 min), pour ne pas bombarder le stockage à chaque
  # frappe. throttle (leading edge, réagit vite) ≠ debounce (trailing edge).
  # throttle() évalue son argument une seule fois → on l'extrait d'abord.
  cookie_throttle_ms <- config_global$protegR2$security$cookie_throttle_ms %||% 240000
  throttled_inputs   <- reactive(reactiveValuesToList(input)) %>% throttle(cookie_throttle_ms)

  observeEvent(throttled_inputs(), {

    # Ne s'exécute que si connecté (sinon on refresh à chaque frappe sur le login).
    req(session$userData$user_info$user_auth())

    now <- Sys.time()

    # session_is_valid() = présence + expiration selon le backend (model_session.R).
    if (!session_is_valid(session, now)) {
      # Token disparu/expiré (autre login détecté) → déconnexion.
      just_logged_out(TRUE)
      session$userData$user_info$user_auth(NULL)
      session$userData$user_info$auth_status("out")   # P4 : renderUI lit auth_status
    } else {
      # Session valide : prolonger l'expiration (cookie_set_user gère les backends).
      cookie_set_user(input, session)
      session$userData$timestamp_cookie_reset(now)
    }
  })


  # ── 2. Contrôle du token toutes les N secondes (Option B) ──────────────────
  #
  # observe + invalidateLater : première exécution immédiate quand user_auth()
  # passe non-NULL (le token vient d'être écrit → présent), puis ré-exécution
  # toutes les token_check_interval_s secondes (défaut 45s). req() stoppe le
  # cycle si l'utilisateur se déconnecte.
  #
  # Pourquoi vérifier le stockage et non get_cookie() ? input$cookies est une
  # snapshot figée au chargement de la page : juste après un login, il serait
  # vide → fausse déconnexion. Le stockage serveur, lui, est toujours cohérent.
  observe({
    req(session$userData$user_info$user_auth())
    token_check_ms <- (config_global$protegR2$security$token_check_interval_s %||% 45) * 1000
    invalidateLater(token_check_ms)

    req(session$userData$user_info$token_value)

    # session_token_exists() = présence du token selon le backend (model_session.R).
    # Si absent (autre login → cookie_validator_delete l'a supprimé, ou expiration),
    # on coupe la session courante SANS perform_logout (pas d'appels lourds ici).
    if (!session_token_exists(session)) {
      # Ordre : bloquer l'auto-login → popup → basculer vers le login.
      just_logged_out(TRUE)
      session$sendCustomMessage("forceDisconnect", list(
        message = "Votre session a ete ouverte sur un autre appareil. Vous avez ete deconnecte."
      ))
      session$userData$user_info$user_auth(NULL)
      session$userData$user_info$auth_status("out")   # P4 : renderUI lit auth_status
    }
  })
}
