print("protegR2_server")
utils::globalVariables(c(
  "config_s3_location_path","config_global",
  "protegR2_load_modules_servers","protegR2_load_modules_UIs","protegR2_login_ui"
))
# ══════════════════════════════════════════════════════════════════════════════
# protegR2_server()
# ══════════════════════════════════════════════════════════════════════════════
#
# Rôle : orchestrer toute la logique serveur de l'application.
#
# Cette fonction est le "chef d'orchestre" : elle initialise la session,
# gère l'authentification (login manuel, auto-login, logout), protège contre
# les attaques brute force, maintient le cookie de session actif, et dispatche
# l'interface entre la page de login et l'application selon l'état de connexion.
#
# Paramètre :
#   style — identique à celui de protegR2_ui() — "sidebar", "navbar", "fluid",
#           "fillable". Doit être le même dans ui.R et server.R (défini une seule
#           fois dans global.R, puis transmis aux deux fonctions).

#' Serveur principal de protegR2
#'
#' Orchestre toute la logique serveur : initialisation de session,
#' login manuel, auto-login par cookie, logout, protection brute force,
#' refresh de session et dispatch du layout.
#'
#' @param input,output,session Parametres standards d'une fonction serveur Shiny
#' @param style Layout : \code{"sidebar"}, \code{"navbar"}, \code{"fluid"}
#'   ou \code{"fillable"}
#' @param pool Pool de connexion postgres (via \code{pool::dbPool()}). Requis
#'   si \code{user_config_backend = "postgres"} dans \code{config_global},
#'   \code{NULL} sinon.
#'
#' @importFrom bslib navset_pill_list navset_underline navset_tab navset_card_underline page_navbar page_fixed page_fillable
#' @importFrom shiny observe observeEvent reactive renderUI req reactiveVal
#'   invalidateLater reactiveValuesToList throttle actionButton icon tagList
#'   isolate updateQueryString getQueryString updateActionButton
#' @importFrom shinyWidgets sendSweetAlert
#' @importFrom dplyr filter pull
#' @importFrom magrittr %>%
#' @importFrom uuid UUIDgenerate
#' @importFrom sodium password_verify
#' @importFrom s3db s3readRDS_HL s3exist_HL
#' @importFrom utilsHL make_tr
#' @importFrom DBI dbGetQuery
#' @importFrom rlang %||%
#'
#' @export
protegR2_server <- function(input, output, session, style = "sidebar", pool = NULL) {


  # ── Initialisation de session ──────────────────────────────────────────────
  #
  # session$userData est un environnement R vide créé automatiquement par Shiny
  # pour chaque connexion utilisateur. Il est :
  #   - Isolé par session : chaque utilisateur a le sien
  #   - Persistant pendant toute la durée de la session (pas réinitialisé)
  #   - Accessible depuis n'importe quel module via session$userData (si la
  #     session principale est passée en paramètre, ce que font les modules
  #     de config de protegR2)
  #
  # On l'utilise comme "état global de session" — alternative propre aux
  # variables globales qui seraient partagées entre toutes les sessions.

  # get0() retourne NULL si config_s3_location n'existe pas dans l'environnement
  # global — c'est le cas en mode local (pas de connexion S3 requise).
  # En mode s3/postgres, la variable est définie dans global.R via
  # set_config_s3_location() / s3_connection_HL() et est lue normalement.
  session$userData$config_s3_location     <- get0("config_s3_location")
  session$userData$config_global          <- config_global
  session$userData$style                  <- style
  session$userData$pool                   <- pool   # NULL si backend != "postgres"
  session$userData$timestamp_cookie_check <- reactiveVal(Sys.time())
  session$userData$timestamp_cookie_reset <- reactiveVal(Sys.time())

  # ── Précomputation du thème bslib ──────────────────────────────────────────
  # Fait une seule fois au démarrage de la session, stocké dans session$userData
  # pour être accessible depuis les templates via page_*(theme = session$userData$theme_bs).
  #
  # Prépare le thème Bootstrap de la session — stocké dans session$userData
  # pour que les templates (sidebar.R, navbar.R…) puissent l'injecter via
  # page_*(theme = session$userData$theme_bs).
  #
  # Un seul thème (theme_avn ou celui défini dans global.R) porte les deux modes
  # dark/light via data-bs-theme — plus besoin de theme_dark_bs / theme_light_bs.
  #
  # Les bs_theme() ne sont pas sérialisables (environnements R) → ils viennent
  # toujours de global.R, jamais de S3.
  session$userData$theme_bs <- protegR2_make_theme(config_global$protegR2$theme)

  # Note : plus de apply_theme() ni de session$setCurrentTheme() dans ce fichier.
  # La bascule dark/light se fait entièrement côté client via l'attribut
  # data-bs-theme (voir handler JS dans protegR2_ui et sendCustomMessage ci-dessous).
  # Avantage : aucune dépendance à session$currentTheme → aucun conflit avec
  # les modals Bootstrap, aucun risque de "cannot change Bootstrap version".

  # Flag de synchronisation pour le toggle dark/light.
  # Rôle : empêcher le toggle observer de s'exécuter pendant le rendu initial
  # de l'UI (quand input$dark_mode_toggle passe de NULL → "dark" à la connexion).
  # Sans ce guard, le toggle écrase la préférence sauvegardée de l'utilisateur.
  # Passe à TRUE une fois la restauration initiale du thème terminée (onFlushed).
  session$userData$dark_mode_ready <- FALSE

  session$userData$idioma <- reactiveVal(config_global$protegR2$lang_default %||% "fr")

  # user_info est la liste centrale d'état de l'utilisateur connecté.

  session$userData$user_info <- list(
    valid_user  = reactiveVal(NULL),  # liste complète des données de l'utilisateur
    token_value = NULL,               # UUID de session (non réactif intentionnellement)
    user_auth   = reactiveVal(NULL),  # NULL = non connecté | username = connecté
    user_role   = reactiveVal(NULL),  # "user" | "admin" | "super_admin" | "dev"

    # auth_status pilote le renderUI (P4 — suppression du flash de login).
    # 3 états : "checking" (auto-login en cours de vérification, on rend le splash)
    #         | "in"  (confirmé connecté → app)
    #         | "out" (confirmé non connecté → page de login).
    # Distinct de user_auth (qui reste NULL/username) : "checking" et "out" ont
    # tous deux user_auth == NULL, mais ne doivent PAS rendre la même page.
    # Valeur initiale "checking" → au démarrage on rend le splash, jamais le login.
    auth_status = reactiveVal("checking")
  )

  # tr() est la fonction de traduction retournée par make_tr().
  # make_tr() crée une closure (une fonction qui "capture" ses paramètres) :
  # elle lit le reactiveVal idioma à chaque appel, donc tr("login") retourne
  # automatiquement la bonne langue sans qu'on ait besoin de la reconfigurer.
  #
  # project_var("i18n_db") remonte sys.frames() pour trouver la variable i18n_db
  # définie dans R/i18n_db.R du projet utilisateur — inaccessible directement
  # depuis le namespace du package installé. L'évaluation est forcée ici, dans
  # le contexte non-réactif du démarrage, évitant l'évaluation paresseuse qui
  # échouerait plus tard depuis un renderUI() ou un reactive().
  tr <- make_tr(i18n = project_var("i18n_db"), lang = session$userData$idioma)

  # ── Compteur d'échecs de connexion (protection brute force) ───────────────
  #
  # Stocké comme reactiveVal local (dans la portée de protegR2_server, pas dans
  # session$userData) car il n'est utilisé que dans ce fichier.
  #
  # Structure de la liste stockée :
  #   list(
  #     count        = 3,                    ← nombre de tentatives échouées
  #     locked_until = 2024-01-15 14:32:00   ← NULL ou horodatage de fin de verrou
  #   )
  #
  # Pourquoi un reactiveVal et pas une variable normale ?
  # Le bloc observeEvent(input$login, ...) doit lire et écrire cet état.
  # Avec une variable normale (count <- 0), la valeur serait réinitialisée
  # à chaque exécution du bloc. reactiveVal() persiste entre les exécutions.
  login_failures <- reactiveVal(list(count = 0, locked_until = NULL))

  # ── Flag anti-reconnexion immédiate après logout ───────────────────────────
  #
  # Problème sans ce flag :
  #   1. L'utilisateur clique "Déconnexion"
  #   2. perform_logout() met user_auth(NULL)
  #   3. L'observe() d'auto-login détecte que user_auth() est NULL
  #   4. Il trouve le cookie encore présent dans le navigateur (suppression async)
  #   5. Il reconnecte l'utilisateur → la déconnexion ne fonctionne pas !
  #
  # Solution : just_logged_out(TRUE) au moment du logout bloque l'auto-login.
  # Il repasse à FALSE au prochain clic sur "Connexion" (login manuel).
  just_logged_out <- reactiveVal(FALSE)

  # ── Capture des fonctions du projet utilisateur ───────────────────────────
  #
  # Les trois fonctions (login_ui, load_modules_UIs, load_modules_servers) sont
  # définies dans R/ du projet et sourcées par Shiny dans un environnement enfant
  # de globalenv() — inaccessible directement depuis un namespace de package.
  #
  # project_fn() remonte la pile d'appels (sys.frames()) pour les trouver.
  # Cela fonctionne uniquement dans un contexte NON-réactif (au démarrage).
  # À l'intérieur d'un renderUI() ou reactive(), la pile d'appels Shiny est
  # différente et sys.frames() ne voit plus la closure de server().
  #
  # Solution : capturer les trois références de fonctions ICI (au démarrage,
  # contexte non-réactif), les stocker dans des variables locales, et les
  # réutiliser partout — y compris dans les contextes réactifs.
  .login_ui        <- project_fn("protegR2_login_ui")
  .load_modules_UIs <- project_fn("protegR2_load_modules_UIs")

  # ── Chargement des modules serveur ────────────────────────────────────────
  # Défini dans protegR2_load_modules_servers.R (copié dans R/ du projet).
  # C'est ici qu'on démarre tous les modules Shiny du projet.
  # Les modules serveur doivent être appelés une fois, au démarrage de la session,
  # même si l'utilisateur n'est pas encore connecté — Shiny les met en attente.
  project_fn("protegR2_load_modules_servers")(sessions, input, session)

  # ── Changement de langue → server_language() ──────────────────────────────
  server_language(input, session)

  # ── Récupération de l'IP client → server_client_ip() ──────────────────────
  server_client_ip(session)


  # ── Connexion (login) → server_login() ────────────────────────────────────
  server_login(input, session, config_global, tr, login_failures, just_logged_out)


  # ── Déconnexion (logout) → server_logout() ────────────────────────────────
  server_logout(input, session, just_logged_out)


  # ── Auto-login via cookie → server_auto_login() ───────────────────────────
  server_auto_login(input, session, config_global, tr, just_logged_out)


  # ── Rendu principal (splash / login / app) → server_render_main() ──────────
  # Contrat template : le composant de navigation doit utiliser id = "nav_tab"
  # (pour l'observer d'URL ci-dessous). L'onglet actif est restauré par les
  # templates via isolate(getQueryString(session))$page.
  server_render_main(output, session, tr, .login_ui, .load_modules_UIs)


  # ══════════════════════════════════════════════════════════════════════════
  # ── Sauvegarde de la page active dans l'URL ───────────────────────────────
  # ══════════════════════════════════════════════════════════════════════════
  #
  # Objectif : écrire le panel actif dans l'URL à chaque navigation, pour
  # pouvoir le restaurer au refresh ou après un auto-login par cookie.
  #
  # updateQueryString("?page=valeur", mode = "push") :
  #   - "push"    → ajoute une entrée dans l'historique du navigateur
  #                 (le bouton "précédent" fonctionne)
  #   - "replace" → remplace l'entrée courante sans créer d'historique
  #   On choisit "push" pour ne pas casser la navigation navigateur.
  #
  # req(user_auth()) : on n'écrit dans l'URL que si l'utilisateur est
  # connecté. Sur la page de login, input$nav_tab n'existe pas (le navset
  # n'est pas rendu), donc ce bloc ne se déclenche pas de toute façon —
  # mais req() le rend explicite et sûr.
  observeEvent(input$nav_tab, {
    req(session$userData$user_info$user_auth())
    updateQueryString(
      paste0("?page=", input$nav_tab),
      mode    = "push",
      session = session
    )
  })


  # ══════════════════════════════════════════════════════════════════════════
  # ── Restauration du mode dark/light au login ──────────────────────════════
  # ══════════════════════════════════════════════════════════════════════════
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


  # ══════════════════════════════════════════════════════════════════════════
  # ── Bascule du mode dark/light au clic du toggle ─────────────────────────
  # ══════════════════════════════════════════════════════════════════════════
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


  # ══════════════════════════════════════════════════════════════════════════
  # ── Refresh du cookie d'activité ──────────────────────────────────────────
  # ══════════════════════════════════════════════════════════════════════════
  #
  # Objectif : maintenir la session active tant que l'utilisateur interagit
  # avec l'application. Sans refresh, le cookie expirerait après inactivity_delay
  # minutes même si l'utilisateur est actif.
  #
  # Mécanisme throttle() :
  #   reactive(reactiveValuesToList(input)) crée un reactive qui "écoute" TOUS
  #   les inputs Shiny en même temps. Il se déclenche à chaque interaction
  #   (clic, saisie, slider, etc.).
  #   throttle(cookie_throttle_ms) limite la fréquence : même si l'utilisateur
  #   clique 1000 fois par minute, ce bloc s'exécute AU MAXIMUM toutes les
  #   cookie_throttle_ms millisecondes (défaut : 240 000 ms = 4 minutes).
  #   Pourquoi 4 min ? Pour éviter de bombarder S3 à chaque frappe de touche.
  #   Le cookie est valide pendant inactivity_delay minutes (ex. 60 min) — le
  #   rafraîchir toutes les 4 min est largement suffisant.
  #
  # throttle() est différent de debounce() :
  #   - throttle : s'exécute immédiatement puis attend N ms avant de pouvoir
  #     s'exécuter à nouveau ("rate limiting")
  #   - debounce : attend N ms d'inactivité avant de s'exécuter ("trailing edge")
  #   On veut throttle ici pour réagir rapidement à la première interaction.
  #
  # La valeur est lue depuis config_global (accessible ici via la closure de
  # protegR2_server — session$userData$config_global est déjà initialisé à ce
  # stade). throttle() évalue son argument une seule fois à la création du
  # reactive, donc on l'extrait d'abord dans une variable locale.
  cookie_throttle_ms <- session$userData$config_global$protegR2$security$cookie_throttle_ms %||% 240000
  throttled_inputs   <- reactive(reactiveValuesToList(input)) %>% throttle(cookie_throttle_ms)

  observeEvent(throttled_inputs(), {

    # req() : ne s'exécute que si l'utilisateur est connecté.
    # Sans ça, le bloc s'exécuterait aussi sur la page de login à chaque frappe
    # dans les champs username/password — inutile et coûteux.
    req(session$userData$user_info$user_auth())

    now         <- Sys.time()
    token_value <- session$userData$user_info$token_value
    backend     <- config_global$protegR2$user_config_backend %||% "none"
    pool        <- session$userData$pool

    # ── Vérification que la session est encore valide ────────────────────────
    #
    # Si le token a disparu ou est expiré → déconnexion (autre login détecté).
    # Si valide → on prolonge l'expiration (cookie_set_user gère les deux backends).
    session_valide <- if (backend == "postgres" && !is.null(pool)) {
      result <- DBI::dbGetQuery(pool,
        "SELECT expiration FROM protegr2.sessions WHERE token_value = $1",
        list(token_value)
      )
      nrow(result) == 1 && result$expiration[1] > now
    } else if (backend == "local") {
      # Vérification en mémoire — aucun appel réseau
      exists(token_value, envir = .local_sessions) &&
        .local_sessions[[token_value]]$expiration > now
    } else {
      # Chemin S3 reconstruit avec l'userID (fichiers session/{userID}__{token}.rds).
      user_id   <- session$userData$user_info$valid_user()$userID
      file_path <- paste0("session/", user_id, "__", token_value, ".rds")
      s3exist_HL(object = file_path) &&
        s3readRDS_HL(object = file_path) %>% pull(expiration) >= now
    }

    if (!session_valide) {
      just_logged_out(TRUE)
      session$userData$user_info$user_auth(NULL)
      session$userData$user_info$auth_status("out")   # P4 : renderUI lit auth_status
    } else {
      # Session valide : prolonger l'expiration (S3 ou postgres via cookie_set_user)
      cookie_set_user(input, session)
      session$userData$timestamp_cookie_reset(now)
    }
  })


  # ══════════════════════════════════════════════════════════════════════════
  # ── Vérification du token S3 toutes les 45 secondes ───────────────────────
  # ══════════════════════════════════════════════════════════════════════════
  #
  # Rôle : détecter en moins d'une minute qu'une autre session a invalidé ce
  # token (connexion simultanée sur un autre appareil — mécanisme Option B).
  #
  # ── Pourquoi S3 et non get_cookie() ? ─────────────────────────────────────
  #
  # get_cookie() lit input$cookies, qui est une SNAPSHOT du navigateur au
  # moment du chargement initial de la page. Quand set_cookie() est appelé
  # pendant la session (au login, au refresh), input$cookies ne se met PAS
  # à jour — il reste figé sur la valeur présente au chargement de la page.
  #
  # Conséquence concrète :
  #   1. Utilisateur arrive → page se charge → input$cookies = {} (vide)
  #   2. Utilisateur se connecte → set_cookie() pose le cookie dans le navigateur
  #   3. user_auth() devient non-NULL → cet observe se déclenche immédiatement
  #   4. get_cookie() lirait input$cookies → toujours {} → retournerait NULL
  #   5. Résultat : fausse déconnexion automatique juste après le login !
  #
  # En vérifiant S3 à la place, on est toujours cohérent :
  #   - Token présent sur S3 → session valide (même juste après login)
  #   - Token absent sur S3  → soit expiré, soit remplacé par un autre login
  #
  # ── Comment invalidateLater fonctionne ici ─────────────────────────────────
  #
  # Ce bloc s'exécute une première fois immédiatement quand user_auth() passe
  # de NULL à une valeur (déclencheur réactif). À ce moment, le token vient
  # d'être écrit sur S3 → s3exist_HL() retourne TRUE → rien ne se passe.
  # Ensuite, invalidateLater(token_check_interval_ms) programme une ré-exécution
  # toutes les N secondes (défaut : 45s = 45 000 ms), puis N secondes après
  # celle-là, etc. — boucle infinie jusqu'à la fermeture de la session ou la
  # déconnexion (req() stopperait le cycle si user_auth redevient NULL).
  #
  # L'intervalle est lu depuis config_global$protegR2$security$token_check_interval_s
  # (en secondes, converti en ms pour invalidateLater).
  observe({
    req(session$userData$user_info$user_auth())
    token_check_ms <- (session$userData$config_global$protegR2$security$token_check_interval_s %||% 45) * 1000
    invalidateLater(token_check_ms)

    token_value <- session$userData$user_info$token_value
    req(token_value)

    backend <- config_global$protegR2$user_config_backend %||% "none"
    pool    <- session$userData$pool

    # ── Vérification que le token existe encore côté serveur ──────────────────
    #
    # Si le token a disparu (autre login → cookie_validator_delete() l'a supprimé,
    # ou expiration naturelle), on invalide la session locale.
    # On n'appelle PAS perform_logout() ici — on coupe seulement la session courante.
    #
    # Ordre intentionnel :
    #   1. just_logged_out(TRUE)  → bloque l'auto-login pendant que le popup s'affiche
    #   2. sendCustomMessage(...) → affiche le popup (asynchrone côté client)
    #   3. user_auth(NULL)        → bascule vers la page de login
    token_existe <- if (backend == "postgres" && !is.null(pool)) {
      result <- DBI::dbGetQuery(pool,
        "SELECT COUNT(*) AS n FROM protegr2.sessions WHERE token_value = $1",
        list(token_value)
      )
      result$n > 0
    } else if (backend == "local") {
      # Vérification en mémoire — token présent et non expiré
      exists(token_value, envir = .local_sessions) &&
        .local_sessions[[token_value]]$expiration > Sys.time()
    } else {
      # Chemin S3 reconstruit avec l'userID (fichiers session/{userID}__{token}.rds).
      user_id   <- session$userData$user_info$valid_user()$userID
      file_path <- paste0("session/", user_id, "__", token_value, ".rds")
      s3exist_HL(object = file_path)
    }

    if (!token_existe) {
      just_logged_out(TRUE)
      session$sendCustomMessage("forceDisconnect", list(
        message = "Votre session a ete ouverte sur un autre appareil. Vous avez ete deconnecte."
      ))
      session$userData$user_info$user_auth(NULL)
      session$userData$user_info$auth_status("out")   # P4 : renderUI lit auth_status
    }
  })


  # ══════════════════════════════════════════════════════════════════════════
  # ── Nettoyage à la fermeture de session ───────────────────────────────────
  # ══════════════════════════════════════════════════════════════════════════
  #
  # onSessionEnded() est un callback appelé par Shiny quand la connexion
  # WebSocket entre le navigateur et le serveur est fermée (fermeture d'onglet,
  # navigation vers une autre page, perte de réseau, etc.).
  #
  # Important : à ce moment, les valeurs réactives ne sont plus accessibles.
  # On peut seulement utiliser des valeurs non réactives — c'est pourquoi on
  # utilise session$user (non réactif) et session$token (non réactif).
  #
  # Pourquoi ne pas appeler perform_logout() ici ?
  # perform_logout() fait des appels S3 et utilise des reactiveVal — non
  # disponibles après onSessionEnded. On fait juste le nettoyage minimal :
  # supprimer l'entrée dans l'objet global "sessions". Le fichier S3 expirera
  # naturellement ou sera supprimé au prochain login de cet utilisateur.
  session$onSessionEnded(function() {
    if (!is.null(session$user)) {
      rm(list = session$token, envir = sessions)
    }
  })

}

# ── Fonctions définies dans le projet utilisateur, pas dans le package ────────
#
# Ces trois fonctions sont intentionnellement absentes du package protegR2.
# Elles sont copiées dans le dossier R/ du projet utilisateur lors de
# l'initialisation (protegR2_copy_files()), car elles sont conçues pour
# être personnalisées par projet :
#
#   protegR2_login_ui()            → apparence de la page de login (logo, fond, couleurs)
#   protegR2_load_modules_UIs()    → liste des nav_panel() selon le rôle utilisateur
#   protegR2_load_modules_servers()→ démarrage des modules Shiny du projet
#
# R CMD check signalerait "no visible global function definition" pour ces noms,
# car il n'a pas accès au code du projet utilisateur. utils::globalVariables()
# supprime cet avertissement en déclarant explicitement que ces noms sont connus
# et définis dans un environnement externe au package.
#
# C'est le mécanisme standard prévu par R pour exactement ce cas de figure.
# Voir aussi : utils::globalVariables() dans service_auth.R pour
# le même patron appliqué à d'autres variables externes.
utils::globalVariables(c(
  "protegR2_login_ui",
  "protegR2_load_modules_UIs",
  "protegR2_load_modules_servers"
))
