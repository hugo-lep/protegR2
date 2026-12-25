# ══════════════════════════════════════════════════════════════════════════════
# helpers_ui.R — composants & écrans UI partagés
# ══════════════════════════════════════════════════════════════════════════════
#
# Regroupe les helpers UI réutilisables : contrôles de layout, sélecteur de
# langue, thème, panneau dropdown, et l'écran splash (P4).
# Petites fonctions UI réutilisables dans plusieurs templates
# (sidebar, fluid, fixed, fillable...).
#
# Pourquoi ici plutôt que dans chaque template ?
#   Les templates sont des fichiers *copiés dans le projet utilisateur* — ils
#   ne font pas partie du package compilé. Si cette logique était dans les
#   templates, toute modification obligerait l'utilisateur à ré-copier ses
#   fichiers. En la gardant dans le package, un simple `devtools::load_all()`
#   (ou une mise à jour du package) suffit — les templates appellent la
#   fonction sans en embarquer le code.
# ══════════════════════════════════════════════════════════════════════════════


#' Contrôles de layout communs à plusieurs templates protegR2
#'
#' Retourne un `tagList()` contenant :
#'   - Le CSS qui masque les boutons fixes (logout + langue) rendus par
#'     `protegR2_ui()` / `protegR2_server()`. Ces boutons positionnés en
#'     `position: fixed` sont utiles dans les templates minimalistes (fixed,
#'     fillable) mais entrent en conflit avec les layouts qui placent ces
#'     éléments dans leur propre structure (sidebar, navbar, fluid).
#'   - Optionnellement, un bouton engrenage flottant pour ouvrir la modal
#'     de configuration (`open_config_modal`).
#'
#' @param gear Logical. `TRUE` (défaut) = inclure le bouton engrenage flottant.
#'   Mettre `FALSE` si le template gère la configuration autrement (ex : via
#'   un `nav_menu()` dans la navbar).
#'
#' @return Un `tagList` contenant les éléments HTML à inclure dans le rendu
#'   du template, typiquement au début du `tagList()` principal.
#'
#' @export
#'
#' @examples
#' \dontrun{
#' # Dans un template UI (nécessite un contexte Shiny) :
#' tagList(
#'   protegr2_layout_controls(gear = TRUE),
#'   page_fluid(...)
#' )
#' }
protegr2_layout_controls <- function(gear = TRUE) {

  # ── CSS : masquer les boutons fixes de protegR2 ───────────────────────────
  #
  # protegR2_ui() rend deux éléments en position: fixed en haut à droite :
  #   - .protegr2-logout-fixed : le bouton « Se déconnecter »
  #   - .protegr2-idioma-fixed  : le sélecteur de langue
  #
  # Dans les templates qui placent ces éléments dans leur propre zone
  # (header flexbox, navbar, bas du sidebar), on les masque ici pour éviter
  # qu'ils se superposent au contenu.
  #
  # Note : il n'y a PAS de .protegr2-darkmode-fixed à masquer. Contrairement à
  # logout/langue, le toggle dark/light n'a pas de version fixe — c'est un web
  # component à état bidirectionnel (input_dark_mode) qui ne tolère pas deux
  # instances avec le même inputId. Il est rendu une seule fois, directement
  # dans le header du template. Voir le commentaire dans protegR2_ui().
  #
  # !important est requis car les styles inline de ces éléments ont une
  # priorité CSS élevée.
  hide_fixed <- tags$style(HTML("
    .protegr2-logout-fixed   { display: none !important; }
    .protegr2-idioma-fixed   { display: none !important; }
  "))

  # ── Bouton engrenage flottant (optionnel) ─────────────────────────────────
  #
  # Placé en bas à droite de l'écran, z-index 9997 pour passer au-dessus
  # du contenu sans interférer avec les modals Bootstrap (z-index ~1050).
  #
  # L'inputId "open_config_modal" est écouté dans
  # protegR2_load_modules_servers.R — voir le bloc observeEvent dédié.
  #
  # Ce bouton est optionnel (gear = FALSE) pour les templates qui intègrent
  # la configuration directement dans leur navigation (ex: navbar via
  # nav_menu("Configuration")).
  gear_button <- if (gear) {
    tags$div(
      style = "position: fixed; bottom: 24px; right: 24px; z-index: 9997;",
      actionButton(
        inputId = "open_config_modal",
        label   = NULL,
        icon    = icon("gear"),
        class   = "btn btn-secondary",
        style   = "border-radius: 50%; width: 46px; height: 46px; padding: 0;",
        title   = "Configuration"
      )
    )
  }

  # ── Retour ────────────────────────────────────────────────────────────────
  # tagList() accepte NULL silencieusement — si gear = FALSE, gear_button est
  # NULL et tagList() l'ignore proprement. Pas besoin de if/else ici.
  tagList(hide_fixed, gear_button)
}


# ── Fonction interne : convertir une spec de thème en bs_theme() ──────────────
#
# Accepte trois formes de theme_spec :
#   bs_theme() déjà construit    → retourné tel quel (cas nominal : theme_avn())
#   list(bootswatch, primary)    → converti en bs_theme(version=5, ...) (rétro-compat S3)
#   NULL                         → fallback sur theme_avn() (thème par défaut du package)
#
# Pas de bloc Roxygen (#') — fonction interne sans @export.
# Les imports sont déjà déclarés via les fonctions exportées du package.
protegR2_make_theme <- function(theme_spec = NULL) {

  # Cas 1 : bs_theme() déjà construit (ex: theme_avn() injecté dans global.R).
  # Retour immédiat — c'est le chemin nominal depuis la migration multi-modes.
  if (inherits(theme_spec, "bs_theme")) return(theme_spec)

  # Cas 2 : liste list(bootswatch = "...", primary = "...").
  # Rétro-compatibilité : les anciens projets qui stockaient une spec simple sur S3
  # (avant theme_avn) continuent de fonctionner. Produit un thème mono-mode.
  if (is.list(theme_spec) && !is.null(theme_spec$bootswatch)) {
    return(bslib::bs_theme(
      version    = 5,
      bootswatch = theme_spec$bootswatch,
      primary    = theme_spec$primary %||% "#3c8dbc"
    ))
  }

  # Cas 3 : NULL ou valeur inattendue → thème par défaut du package.
  # theme_avn() est défini dans R/theme_avn.R — toujours disponible après load_all().
  theme_avn()
}


#' Dropdown de sélection de langue pour les templates protegR2
#'
#' Construit le bouton Bootstrap dropdown permettant à l'utilisateur de changer
#' la langue de l'interface. Retourne `NULL` si `config_global$protegR2$lang_choice` est
#' `FALSE`, ce que `tagList()` ignore silencieusement.
#'
#' Les langues disponibles sont lues depuis `config_global$protegR2$lang_options`
#' (liste nommée définie dans `global.R`) — ajouter ou retirer une langue dans
#' `global.R` suffit, sans toucher aux templates ni à cette fonction.
#'
#' @param config_global Liste de configuration de l'application. Doit contenir :
#'   - `$show_idioma`      : logical, afficher ou non le sélecteur
#'   - `$supported_idiomas`: liste nommée `list(fr = list(mini_label, label), ...)`
#' @param idioma Character. Code de la langue courante (ex. `"fr"`, `"en"`).
#'   Typiquement `session$userData$idioma()` — le reactiveVal mis à jour par
#'   `observeEvent(input$select_idioma, ...)` dans `protegR2_server()`.
#'
#' @return Un `tags$div` Bootstrap dropdown, ou `NULL` si `show_idioma` est FALSE.
#'
#' @importFrom purrr imap
#'
#' @export
#'
#' @examples
#' \dontrun{
#' # Dans un template UI (nécessite un contexte Shiny + config_global chargé) :
#' lang_dropdown <- protegr2_lang_dropdown(config_global, session$userData$idioma())
#' }
protegr2_lang_dropdown <- function(config_global, idioma) {

  # ── Garde : sélecteur masqué ──────────────────────────────────────────────
  # Retourner NULL (et non tagList() vide) permet à l'appelant d'utiliser
  # lang_dropdown directement dans tagList() ou tags$div() sans condition
  # supplémentaire — Shiny/htmltools ignorent les NULL dans ces contextes.
  if (!(config_global$protegR2$lang_choice %||% TRUE)) return(NULL)

  # ── Label affiché sur le bouton ───────────────────────────────────────────
  # On lit mini_label depuis lang_options via le code langue courant.
  # Ex : idioma = "fr" → lang_options[["fr"]]$mini_label → "FR"
  mini_label <- config_global$protegR2$lang_options[[idioma]]$mini_label

  # ── Dropdown Bootstrap ────────────────────────────────────────────────────
  # data-bs-toggle="dropdown" : active le comportement natif Bootstrap 5
  # (pas besoin de JS supplémentaire).
  #
  # Shiny.setInputValue avec {priority: 'event'} force le déclenchement
  # même si la langue sélectionnée est identique à la valeur courante —
  # sans cette option, Shiny ignorerait un clic sur la langue déjà active.
  tags$div(
    class = "dropdown",
    tags$button(
      class            = "btn btn-outline-secondary btn-sm dropdown-toggle",
      `data-bs-toggle` = "dropdown",
      `aria-expanded`  = "false",
      tagList(icon("globe"), " ", mini_label)
    ),
    # imap() passe simultanément le nom ("fr", "en"...) et la valeur
    # (list(mini_label, label)) — les deux sont nécessaires ici.
    tags$ul(
      class = "dropdown-menu dropdown-menu-end",
      purrr::imap(config_global$protegR2$lang_options, function(lang, ref) {
        tags$li(tags$a(
          class   = "dropdown-item",
          href    = "#",
          onclick = sprintf("Shiny.setInputValue('select_idioma', '%s', {priority: 'event'})", ref),
          lang$label
        ))
      })
    )
  )
}
#' Panneau dropdown pour le header
#'
#' Un panneau qui s'ouvre/se ferme au clic d'un [protegr2_badge_button()].
#' A placer dans le UI, par exemple dans le `...` de `page_sidebarHL()` ou dans
#' un `tagList()` apres le layout principal.
#'
#' Le lien avec le bouton se fait via `panel_id` dans [protegr2_badge_button()] :
#' le `panel_id` doit correspondre a l'`id` du `protegr2_dropdown_panel()`.
#'
#' @param id Identifiant HTML du panneau. Doit correspondre au `panel_id` du
#'   [protegr2_badge_button()] associe.
#' @param ... Contenu du panneau.
#' @param width Largeur du panneau en pixels. Defaut `280`.
#' @param align Alignement horizontal : `"right"` (defaut) ou `"left"`.
#'
#' @return Un tag HTML.
#'
#' @export
protegr2_dropdown_panel <- function(id, ..., width = 280, align = "right") {
  align <- match.arg(align, c("right", "left"))
  pos   <- if (align == "right") "right:12px;" else "left:12px;"

  htmltools::tags$div(
    id    = id,
    class = "pr2-dropdown-panel",
    style = paste0("width:", width, "px;", pos, "display:none;"),
    ...
  )
}
# ══════════════════════════════════════════════════════════════════════════════
# Splash — écran de chargement (P4)
# ══════════════════════════════════════════════════════════════════════════════
#
# Écran de chargement affiché pendant l'état "checking" de auth_status (P4).
# Voir protegR2_server() : tant que le serveur n'a pas confirmé la validité du
# cookie de session (auto-login), on rend ce splash plutôt que la page de login.
# Cela évite le "flash" de login pour un utilisateur déjà connecté qui rafraîchit.
# ══════════════════════════════════════════════════════════════════════════════


#' Écran de chargement (splash) affiché pendant la vérification de l'auto-login
#'
#' @description
#' Rendu pendant l'état "checking" : spinner neutre + titre de l'application,
#' sur le fond du thème bslib.
#'
#' Choix de conception :
#' - **Aucune image / aucun asset.** Le splash s'affiche AVANT toute confirmation
#'   serveur (frontière de sécurité : aucun contenu protégé n'est rendu) et doit
#'   rester léger et instantané. Pas de dépendance au fond personnalisable de
#'   `protegR2_login_ui.R` (dont le CSS n'est de toute façon pas encore dans le
#'   DOM à ce stade).
#' - **Theme-aware.** Le fond suit `var(--bs-body-bg)` et le spinner
#'   `var(--bs-primary)` → cohérent avec dark/light sans configuration.
#' - **Titre réutilisé.** `config_global$header_title`, exactement comme la page
#'   de login — pas de nouvelle source de vérité.
#'
#' @param config_global Configuration globale (pour le titre de l'application).
#'
#' @return Un `tagList` (le splash plein écran + son CSS).
#'
#' @importFrom shiny tagList tags div HTML
#' @importFrom rlang %||%
#'
#' @noRd
protegR2_splash_ui <- function(config_global) {

  title <- config_global$header_title %||% "Application"

  tagList(

    div(
      class = "protegr2-splash",
      div(
        class = "protegr2-splash-inner",
        # role/aria : le spinner annonce un chargement aux lecteurs d'écran.
        div(
          class = "protegr2-splash-spinner",
          role  = "status",
          `aria-label` = "Chargement"
        ),
        div(class = "protegr2-splash-title", title)
      )
    ),

    tags$style(HTML("
      /* Plein écran, centré, fond du thème bslib (suit dark/light). */
      .protegr2-splash {
        position: fixed;
        inset: 0;
        display: flex;
        align-items: center;
        justify-content: center;
        background: var(--bs-body-bg);
        z-index: 1;
      }

      .protegr2-splash-inner { text-align: center; }

      /* Spinner CSS pur — couleur d'accent = primary du thème. */
      .protegr2-splash-spinner {
        width: 3rem;
        height: 3rem;
        margin: 0 auto 1rem;
        border: 0.3rem solid var(--bs-secondary-bg, rgba(0, 0, 0, 0.1));
        border-top-color: var(--bs-primary, #3c8dbc);
        border-radius: 50%;
        animation: protegr2-spin 0.8s linear infinite;
      }

      .protegr2-splash-title {
        color: var(--bs-body-color);
        font-family: var(--bs-body-font-family);
        font-weight: 600;
        font-size: 1.1rem;
      }

      @keyframes protegr2-spin { to { transform: rotate(360deg); } }
    "))
  )
}
