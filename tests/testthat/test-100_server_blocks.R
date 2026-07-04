# Tests des blocs serveur extraits (100_server_blocks.R, Phase D.3).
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


# ── server_login() (intégration, backend local) ──────────────────────────────

# config_global local avec un utilisateur de test (aucun host restreint).
local_login_config <- function() {
  user_df <- data.frame(
    userID           = 7L,
    username         = "alice",
    hash_password    = "hash-x",
    role             = "user",
    active           = TRUE,
    expire_date      = as.Date(NA),
    dev_access       = FALSE,
    inactivity_delay = 30,
    stringsAsFactors = FALSE
  )
  list(protegR2 = list(
    user_config_backend = "local",
    local_users_auth    = user_df,
    security            = list()   # pas de restricted_hosts, seuils par défaut
  ))
}

test_that("server_login : mauvais mot de passe → alerte + compteur d'échecs, pas de bascule", {
  cfg     <- local_login_config()
  lf      <- mock_reactiveval(list(count = 0, locked_until = NULL))
  jlo     <- mock_reactiveval(FALSE)
  ua      <- mock_reactiveval(NULL)
  alerted <- FALSE

  local_mocked_bindings(
    password_verify = function(hash, pw) FALSE,                       # mauvais mdp
    sendSweetAlert  = function(...) { alerted <<- TRUE; invisible(NULL) }
  )

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info <- list(user_auth = ua)
      server_login(input, session, cfg, identity, lf, jlo)
    },
    {
      session$setInputs(username = "alice", password = "wrong", login = 1)

      expect_true(alerted)          # alerte "identifiants invalides"
      expect_equal(lf()$count, 1)   # compteur d'échecs incrémenté
      expect_null(ua())             # pas de bascule (user_auth reste NULL)
    }
  )
})

test_that("server_login : login réussi bascule vers l'app", {
  cfg <- local_login_config()
  lf  <- mock_reactiveval(list(count = 0, locked_until = NULL))
  jlo <- mock_reactiveval(FALSE)
  ua  <- mock_reactiveval(NULL)
  as_ <- mock_reactiveval("checking")

  login_done  <- FALSE
  invalidated <- FALSE
  local_mocked_bindings(
    password_verify         = function(hash, pw) TRUE,               # bon mdp
    perform_login           = function(valid_user, token_value, input, session) { login_done <<- TRUE; invisible(NULL) },
    cookie_validator_delete = function(users, session, except = NULL, user_ids = NULL) { invalidated <<- TRUE; invisible(NULL) }
  )

  # server_login fait sessions[[session$token]] <- ... → global requis.
  assign("sessions", new.env(parent = emptyenv()), envir = globalenv())
  withr::defer(rm(list = "sessions", envir = globalenv()))

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info <- list(user_auth = ua, auth_status = as_)
      server_login(input, session, cfg, identity, lf, jlo)
    },
    {
      session$setInputs(username = "alice", password = "secret", login = 1)

      expect_true(login_done)       # perform_login appelé
      expect_true(invalidated)      # cookie_validator_delete appelé
      expect_equal(ua(),  "alice")  # user_auth ← username
      expect_equal(as_(), "in")     # auth_status ← "in" (bascule app, P4)
    }
  )
})

# ── server_auto_login() (intégration, backend local) ─────────────────────────

test_that("server_auto_login : cookie valide → reconnexion (user_auth + auth_status in)", {
  cfg <- local_login_config()   # backend local + user alice (userID 7)
  jlo <- mock_reactiveval(FALSE)
  ua  <- mock_reactiveval(NULL)
  as_ <- mock_reactiveval("checking")
  login_done <- FALSE

  local_mocked_bindings(
    cookie_auto_login = function(input, session) {
      data.frame(token_value = "tok-abc", username = "alice", stringsAsFactors = FALSE)
    },
    perform_login = function(valid_user, token_value, input, session) { login_done <<- TRUE; invisible(NULL) }
  )
  assign("sessions", new.env(parent = emptyenv()), envir = globalenv())
  withr::defer(rm(list = "sessions", envir = globalenv()))

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info <- list(user_auth = ua, auth_status = as_)
      server_auto_login(input, session, cfg, identity, jlo)
    },
    {
      session$flushReact()          # force l'observe() (aucune dépendance réactive)
      expect_true(login_done)       # perform_login appelé (session prolongée)
      expect_equal(ua(),  "alice")  # user_auth ← username
      expect_equal(as_(), "in")     # bascule vers l'app
    }
  )
})

test_that("server_auto_login : pas de cookie valide → auth_status out", {
  cfg <- local_login_config()
  jlo <- mock_reactiveval(FALSE)
  ua  <- mock_reactiveval(NULL)
  as_ <- mock_reactiveval("checking")

  local_mocked_bindings(cookie_auto_login = function(input, session) NULL)

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info <- list(user_auth = ua, auth_status = as_)
      server_auto_login(input, session, cfg, identity, jlo)
    },
    {
      session$flushReact()
      expect_null(ua())             # pas de reconnexion
      expect_equal(as_(), "out")    # bascule vers le login (P4)
    }
  )
})

# ── server_render_main() (renderUI splash / login / app) ──────────────────────

# Monte server_render_main avec un auth_status CONSTANT et des stubs UI marqués,
# puis retourne le HTML de output$main_ui. auth_status fixe → pas de re-rendu.
# Le HTML est capturé par <<- DANS l'expr (testServer ne retourne pas sa valeur).
render_main_html <- function(status) {
  html <- NULL
  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info     <- list(auth_status = function() status)
      session$userData$config_global <- list()   # header_title absent → "Application"
      server_render_main(
        output, session, identity,
        function(config, tr)  shiny::tags$div("MARQUEUR-LOGIN"),
        function(session, tr) shiny::tags$div("MARQUEUR-APP")
      )
    },
    { html <<- as.character(output$main_ui) }
  )
  html
}

# all = FALSE : output$main_ui rend un VECTEUR (HTML + dépendances) ; on vérifie
# qu'AU MOINS un élément contient le marqueur.
test_that("server_render_main : auth_status 'checking' → splash", {
  expect_match(render_main_html("checking"), "protegr2-splash", all = FALSE)
})

test_that("server_render_main : auth_status 'out' → page de login", {
  expect_match(render_main_html("out"), "MARQUEUR-LOGIN", all = FALSE)
})

test_that("server_render_main : auth_status 'in' → app (layout + bouton logout)", {
  html <- render_main_html("in")
  expect_match(html, "MARQUEUR-APP", all = FALSE)   # layout du projet rendu
  expect_match(html, "logout",       all = FALSE)   # bouton logout core présent
})
