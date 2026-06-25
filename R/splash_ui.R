# ══════════════════════════════════════════════════════════════════════════════
# splash_ui.R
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
