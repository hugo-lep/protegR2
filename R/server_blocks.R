# ══════════════════════════════════════════════════════════════════════════════
# server_blocks.R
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
