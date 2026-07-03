# Tests des blocs serveur extraits (server_blocks.R, Phase D.3).
#
# Ces fonctions installent des observers → on les teste dans un contexte réactif
# via shiny::testServer() : il fournit une MockShinySession, on simule des inputs
# avec session$setInputs(), et on vérifie les effets de bord.

test_that("server_logout : le clic logout appelle perform_logout et bloque l'auto-login", {
  logout_called <- FALSE
  # perform_logout est appelée en bare dans server_logout → mock namespace protegR2.
  local_mocked_bindings(
    perform_logout = function(session) { logout_called <<- TRUE; invisible(NULL) }
  )

  jlo <- mock_reactiveval(FALSE)   # faux just_logged_out (helper-protegR2.R)

  shiny::testServer(
    function(input, output, session) server_logout(input, session, jlo),
    {
      session$setInputs(logout = 1)   # simule le clic sur "Déconnexion"

      expect_true(logout_called)      # perform_logout déclenché
      expect_true(jlo())              # just_logged_out passé à TRUE
    }
  )
})

test_that("server_language : changer input$select_idioma met à jour idioma", {
  idioma <- mock_reactiveval("fr")   # faux reactiveVal session$userData$idioma

  shiny::testServer(
    function(input, output, session) {
      session$userData$idioma <- idioma
      server_language(input, session)
    },
    {
      session$setInputs(select_idioma = "en")
      expect_equal(idioma(), "en")
    }
  )
})

# server_client_ip : test d'observer différé — il dépend de
# session$clientData$url_hostname, peu commode à simuler avec MockShinySession,
# et c'est du wiring trivial autour de fetch_client_ip().
