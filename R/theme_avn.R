#' Thème AVN — un seul thème bslib portant plusieurs modes (light / dark)
#'
#' Retourne un objet \code{bslib::bs_theme()} unique qui définit *à la fois* sa
#' version claire et sa version sombre via le mécanisme natif de Bootstrap 5.3 :
#' l'attribut HTML \code{data-bs-theme}. On bascule de mode en changeant
#' simplement cet attribut (\code{data-bs-theme="dark"} / \code{"light"}) —
#' aucun \code{session$setCurrentTheme()}, aucune recompilation Sass, aucune
#' réinjection de CSS. La bascule est donc instantanée et n'interfère jamais
#' avec d'autres composants (modals, etc.).
#'
#' @section Pourquoi pas un bootswatch comme darkly:
#' Le Sass d'un bootswatch comme \emph{darkly} applique son fond sombre de
#' manière \strong{globale} (non scopée à \code{data-bs-theme}). Il écraserait
#' donc le mode clair. Pour avoir light ET dark dans un seul thème, on part de
#' la base Bootstrap et on \strong{recrée} le look de darkly dans le bloc
#' \code{[data-bs-theme='dark']} à l'aide des variables CSS de Bootstrap 5.3.
#'
#' @section Ajouter un mode:
#' Bootstrap 5.3 accepte n'importe quelle valeur de \code{data-bs-theme}
#' (pas seulement light/dark). Pour un 3e mode, ajouter un bloc
#' \code{[data-bs-theme='mon_mode'] \{ ... \}} dans \code{bs_add_rules()} et
#' poser l'attribut correspondant côté client.
#'
#' @return Un objet \code{bs_theme} (Bootstrap 5) prêt à passer à un
#'   \code{page_*()} bslib ou à \code{bootstrapLib()}.
#' @export
theme_avn <- function() {

  # ── Base commune aux deux modes ─────────────────────────────────────────────
  # Tout ce qui ne change PAS entre clair et sombre se déclare ici, une seule
  # fois : la couleur d'accent (primary) et la police. Garder un primary
  # identique dans les deux modes assure une identité visuelle cohérente.
  #
  # Note police : darkly utilise nativement "Lato". On conserve "Inter" (ton
  # choix de marque actuel) ; pour coller davantage à darkly, remplacer par
  # bslib::font_google("Lato").
  theme <- bslib::bs_theme(
    version   = 5,
    primary   = "#3c8dbc",
    base_font = bslib::font_google("Inter")
  )

  # ── Définition des deux modes via variables CSS Bootstrap 5.3 ───────────────
  # On ne redéclare QUE les variables qui diffèrent d'un mode à l'autre. Tout le
  # reste (espacements, typographie, comportement des composants) reste partagé.
  #
  # Les variables --bs-*-rgb sont nécessaires car Bootstrap les utilise dans des
  # rgba() (ombres, survols translucides…) ; les omettre laisserait certaines
  # zones avec les valeurs du mode clair par défaut.
  theme <- bslib::bs_add_rules(theme, "
    /* ────────────────────────── MODE CLAIR ──────────────────────────────────
       Équivalent clair, sobre, assorti au mode sombre (mêmes proportions de
       contraste, même primary #3c8dbc). Inspiré d'un thème clair type flatly. */
    [data-bs-theme='light'] {
      --bs-body-bg:        #ffffff;
      --bs-body-bg-rgb:    255, 255, 255;
      --bs-body-color:     #212529;
      --bs-body-color-rgb: 33, 37, 41;

      --bs-secondary-bg:   #f8f9fa;   /* surfaces : cartes, en-têtes        */
      --bs-tertiary-bg:    #f1f3f5;   /* zones discrètes : survols, rayures */
      --bs-border-color:   #dee2e6;

      --bs-emphasis-color:  #000000;
      --bs-secondary-color: #6c757d;  /* texte atténué (muted)             */
      --bs-tertiary-color:  #adb5bd;

      --bs-heading-color:  #2c3e50;
    }

    /* ────────────────────────── MODE SOMBRE ──────────────────────────────────
       Recrée la palette de bootswatch 'darkly' :
         body  #222222   surfaces #303030   bordures #434343   texte #ffffff   */
    [data-bs-theme='dark'] {
      --bs-body-bg:        #222222;
      --bs-body-bg-rgb:    34, 34, 34;
      --bs-body-color:     #ffffff;
      --bs-body-color-rgb: 255, 255, 255;

      --bs-secondary-bg:   #303030;   /* cartes, panneaux                  */
      --bs-tertiary-bg:    #2b2b2b;   /* survols, rayures de tableaux       */
      --bs-border-color:   #434343;

      --bs-emphasis-color:  #ffffff;
      --bs-secondary-color: rgba(255, 255, 255, 0.75);  /* muted clair      */
      --bs-tertiary-color:  rgba(255, 255, 255, 0.50);

      --bs-heading-color:  #ffffff;
    }
  ")

  theme
}
