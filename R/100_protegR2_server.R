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


  # ── Sauvegarde de la page active dans l'URL → server_url_restore() ─────────
  server_url_restore(input, session)


  # ── Mode dark/light (restauration au login + toggle) → server_theme() ─────
  server_theme(input, session, config_global)


  # ── Maintien + contrôle de session → server_session_checks() ──────────────
  # Refresh d'activité (throttlé) + vérification périodique du token (Option B).
  # Le branchement backend est dans model_session.R (session_is_valid /
  # session_token_exists), testable sans testServer.
  server_session_checks(input, session, config_global, just_logged_out)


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
