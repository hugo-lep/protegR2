print("protegR2_ui")

# ══════════════════════════════════════════════════════════════════════════════
# protegR2_ui()
# ══════════════════════════════════════════════════════════════════════════════
#
# Rôle : construire la coquille statique de l'application.
# "Statique" signifie qu'elle est évaluée une seule fois au démarrage du serveur,
# avant même qu'un utilisateur se connecte. Elle ne change plus après.
#
# Tout ce qui dépend de l'état de connexion (login / app) est rendu
# dynamiquement côté serveur via uiOutput("main_ui").
#
# Paramètres :
#   config_global — liste chargée depuis S3, contient les paramètres de l'app
#   style         — layout de l'application une fois connecté :
#                     "sidebar"  → navigation verticale à gauche (navset_pill_list)
#                     "navbar"   → onglets horizontaux en haut (navset_tab)
#                     "fluid"    → page libre avec onglets (navset_tab dans page_fluid)
#                     "fillable" → plein écran (navset_card_underline)
#   idioma        — TRUE pour afficher le sélecteur de langue, FALSE pour le cacher

#' Interface utilisateur principale de protegR2
#'
#' Construit la coquille statique de l'application Shiny. Tout ce qui
#' depend de l'etat de connexion est rendu dynamiquement via
#' \code{uiOutput("main_ui")}.
#'
#' @param config_global Liste de configuration chargee depuis S3
#' @param style Layout : \code{"sidebar"}, \code{"navbar"}, \code{"fluid"}
#'   ou \code{"fillable"}
#' @param idioma \code{TRUE} pour afficher le selecteur de langue
#'
#' @importFrom bslib bs_theme page_fluid
#' @importFrom shiny uiOutput tags div selectInput HTML bootstrapLib
#' @importFrom shinyjs useShinyjs
#' @importFrom cookies add_cookie_handlers
#' @importFrom rlang %||%
#'
#' @export
protegR2_ui <- function(config_global, style = "sidebar", idioma = TRUE) {

  # ── Thème bslib (Bootstrap 5) ───────────────────────────────────────────────
  # protegR2_make_theme() accepte trois formes :
  #   NULL                         → thème par défaut (darkly + primary)
  #   list(bootswatch, primary)    → converti en bs_theme(version = 5, ...)
  #   bs_theme() déjà construit    → retourné tel quel
  #
  # Ici on charge toujours le thème sombre au démarrage (theme_dark ou theme).
  # La préférence sauvegardée dans config_user$protegr2$dark_mode est restaurée
  # dans protegR2_server() après login via session$setCurrentTheme().
  #
  # Si light_dark = FALSE (ou absent), theme_dark est NULL → protegR2_make_theme()
  # utilise config_global$protegR2$theme comme fallback — comportement identique
  # à avant l'ajout du toggle.
  # protegR2_make_theme() accepte :
  #   NULL              → fallback sur theme_avn() (thème par défaut du package)
  #   bs_theme()        → retourné tel quel (ex: theme_avn() injecté dans global.R)
  #   list(bootswatch)  → converti en bs_theme(version=5, ...) (rétro-compat S3)
  theme <- protegR2_make_theme(config_global$protegR2$theme)

  # ── Google Analytics (optionnel) ─────────────────────────────────────────────
  # Si config_global$protegR2$ga_id est défini (ex. "G-XXXXXXXXXX"), on injecte
  # automatiquement le script GA4 dans le <head>. Sinon, ga_script vaut NULL
  # et Shiny ignore simplement un élément NULL dans la UI.
  ga_script <- if (!is.null(config_global$protegR2$ga_id)) {
    tagList(
      # Chargement asynchrone du script GA — "async = NA" produit <script async>
      tags$script(
        async = NA,
        src   = paste0("https://www.googletagmanager.com/gtag/js?id=", config_global$protegR2$ga_id)
      ),
      tags$script(HTML(paste0(
        "window.dataLayer = window.dataLayer || [];
         function gtag(){dataLayer.push(arguments);}
         gtag('js', new Date());
         gtag('config', '", config_global$protegR2$ga_id, "');"
      )))
    )
  } else {
    NULL
  }

  # ── Structure de la page ─────────────────────────────────────────────────────
  # add_cookie_handlers() est fourni par le package {cookies}. Il enveloppe
  # la UI pour intercepter les cookies du navigateur et les rendre accessibles
  # côté serveur via input$cookies. Indispensable pour l'auto-login.
  #
  # tagList() est un conteneur neutre — il n'ajoute aucun div dans le DOM.
  # bootstrapLib(theme) injecte le CSS/JS Bootstrap dans <head> sans wrapper.
  # Les templates (sidebar.R, navbar.R, etc.) contiennent chacun leur propre
  # page_*() au niveau racine — aucun div.container-fluid parasite.
  #
  # Pourquoi pas page_fluid(theme=) ici ?
  #   page_fluid() ajouterait un div.container-fluid autour de uiOutput("main_ui"),
  #   ce qui casserait les templates plein écran (page_fillable, page_sidebar…).
  #
  # Le toggle dark/light fonctionne par changement d'attribut HTML :
  #   document.documentElement.setAttribute('data-bs-theme', 'dark'|'light')
  # La feuille CSS Bootstrap est chargée UNE SEULE FOIS (theme_avn porte les deux
  # modes) — aucun setCurrentTheme(), aucune réinjection CSS, aucun conflit modal.

  add_cookie_handlers(
    tagList(
      # bootstrapLib() convertit le bs_theme en dépendances HTML (CSS/JS Bootstrap 5)
      # injectées dans <head> — sans div wrapper, sans hook Shiny.
      bootstrapLib(theme),
      useShinyjs(),   # active les fonctions JS (toggle, hide, show) — doit être appelé 1x dans ui

      tags$head(

        ga_script, # Injection des scripts Google Analytics si configurés, ignoré si NULL

        # ── Toggle dark/light : handler JS + mode initial ────────────────────
        #
        # Approche : un seul bs_theme (theme_avn) porte les deux modes via des
        # règles CSS scopées [data-bs-theme='dark'] / [data-bs-theme='light'].
        # Pour basculer, le serveur envoie 'set_data_bs_theme' et le handler JS
        # pose l'attribut sur <html> — instantané, zéro rechargement CSS.
        #
        # Mode initial : "dark" posé immédiatement (script synchrone avant le
        # premier paint) pour éviter un flash clair au démarrage. Le serveur le
        # corrigera si l'utilisateur préfère le mode clair (restauration au login,
        # voir observeEvent(user_auth()) dans protegR2_server).
        tags$script(HTML("
          // Mode initial avant le premier paint (évite le flash clair).
          document.documentElement.setAttribute('data-bs-theme', 'dark');

          // Handler appelé par session$sendCustomMessage('set_data_bs_theme', mode).
          // On l'enregistre ici (niveau global de la page) et non dans un module
          // pour qu'il soit disponible dès la connexion Shiny, avant tout rendu.
          Shiny.addCustomMessageHandler('set_data_bs_theme', function(mode) {
            document.documentElement.setAttribute('data-bs-theme', mode);
          });
        ")),

        # ── Handler de déconnexion forcée ────────────────────────────────────
        tags$script(HTML("
          Shiny.addCustomMessageHandler('forceDisconnect', function(msg) {
            // SweetAlert2 est charge automatiquement par shinyWidgets.
            // On l'utilise ici pour un popup coherent avec le reste de l'app.
            // Fallback vers alert() natif si Swal n'est pas disponible
            // (environnement de test sans shinyWidgets, etc.).
            // allowOutsideClick: false oblige l'utilisateur a cliquer OK
            // avant que la page se recharge -- evite de rester bloque
            // sur une session zombie.
            if (typeof Swal !== 'undefined') {
              Swal.fire({
                title: 'Session terminee',
                text: msg.message,
                icon: 'warning',
                allowOutsideClick: false,
                confirmButtonText: 'OK'
              }).then(function() {
                location.reload();
              });
            } else {
              alert(msg.message);
              location.reload();
            }
          });
        "))

      ),

      # ── Sélecteur de langue (optionnel) ──────────────────────────────────────
      # Affiché uniquement si config_global$protegR2$lang_choice est TRUE (défaut : TRUE).
      # Visible sur la page de login ET dans l'app — les templates masquent
      # la version fixe (.protegr2-idioma-fixed) et proposent leur propre
      # dropdown intégré à leur layout quand show_idioma est TRUE.
      if (config_global$protegR2$lang_choice %||% TRUE) {
        # Construire les choices depuis lang_options (liste nommée code → list(mini_label, label))
        # Si lang_options est absent (config non migrée), fallback vers les 3 langues par défaut.
        lang_opts <- config_global$protegR2$lang_options %||% list(
          fr = list(mini_label = "FR", label = "Français"),
          en = list(mini_label = "EN", label = "English"),
          es = list(mini_label = "ES", label = "Español")
        )
        lang_choices <- stats::setNames(names(lang_opts),
                                        sapply(lang_opts, `[[`, "label"))
        div(
          class = "protegr2-idioma-fixed",
          style = "position: fixed; top: 10px; right: 15px; z-index: 9999; width: 110px;",
          selectInput(
            inputId  = "select_idioma",
            label    = NULL,
            choices  = lang_choices,
            selected = config_global$protegR2$lang_default %||% "fr",
            width    = "110px"
          )
        )
      },

      # ── Zone principale ───────────────────────────────────────────────────────
      # Toute la logique d'affichage (login vs app) est gérée par le serveur.
      # Le serveur remplace ce placeholder par la page de login ou l'application
      # selon l'état de connexion de l'utilisateur.
      uiOutput("main_ui")

    )
  )
}
