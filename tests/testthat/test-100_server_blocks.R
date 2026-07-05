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

# ── server_url_restore() (sauvegarde ?page= dans l'URL) ───────────────────────

test_that("server_url_restore : navigation → ?page= écrit dans l'URL (si connecté)", {
  ua <- mock_reactiveval("alice")   # utilisateur connecté
  captured_url <- NULL
  local_mocked_bindings(
    updateQueryString = function(query, mode = "replace", session = NULL) {
      captured_url <<- query; invisible(NULL)
    }
  )

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info <- list(user_auth = ua)
      server_url_restore(input, session)
    },
    {
      session$setInputs(nav_tab = "finance")
      expect_equal(captured_url, "?page=finance")
    }
  )
})

test_that("server_url_restore : rien n'est écrit si l'utilisateur n'est pas connecté", {
  ua <- mock_reactiveval(NULL)   # non connecté → req() bloque
  called <- FALSE
  local_mocked_bindings(
    updateQueryString = function(query, mode = "replace", session = NULL) {
      called <<- TRUE; invisible(NULL)
    }
  )

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info <- list(user_auth = ua)
      server_url_restore(input, session)
    },
    {
      session$setInputs(nav_tab = "finance")
      expect_false(called)
    }
  )
})

# ── server_theme() (mode dark/light) ─────────────────────────────────────────

# config_global minimal pour le thème : light_dark activé + backend config_user.
cfg_theme <- function(backend = "postgres") {
  list(protegR2 = list(light_dark = TRUE, user_config_backend = backend))
}

test_that("server_theme : le toggle bascule dark → light et persiste la préférence", {
  cfg   <- cfg_theme("postgres")     # backend != none → persistance
  ua    <- mock_reactiveval("alice") # utilisateur connecté
  saved <- NULL

  # get_user_config lu par les deux observers ; set_user_config capture la persistance.
  local_mocked_bindings(
    get_user_config = function(session) list(protegr2 = list(dark_mode = "dark")),
    set_user_config = function(config, session) { saved <<- config; invisible(NULL) }
  )

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info         <- list(user_auth = ua)
      session$userData$dark_mode_ready   <- TRUE     # déverrouille le toggle (guard)
      session$userData$dark_mode_applied <- "dark"   # état courant
      server_theme(input, session, cfg)
    },
    {
      # ignoreInit = TRUE avale le 1er événement non-NULL : on pose d'abord l'état
      # initial du bouton (= 0, avalé), puis le clic (= 1) déclenche UNE bascule.
      session$setInputs(dark_mode_toggle = 0)         # état initial (avalé par ignoreInit)
      session$setInputs(dark_mode_toggle = 1)         # clic effectif sur le toggle

      expect_equal(session$userData$dark_mode_applied, "light") # bascule dark → light
      expect_equal(saved$protegr2$dark_mode, "light")           # préférence persistée
    }
  )
})

test_that("server_theme : le toggle ne persiste rien en backend local", {
  cfg <- cfg_theme("local")          # backend local → pas d'écriture config_user
  ua  <- mock_reactiveval("alice")
  set_called <- FALSE

  local_mocked_bindings(
    get_user_config = function(session) list(protegr2 = list(dark_mode = "dark")),
    set_user_config = function(config, session) { set_called <<- TRUE; invisible(NULL) }
  )

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info         <- list(user_auth = ua)
      session$userData$dark_mode_ready   <- TRUE
      session$userData$dark_mode_applied <- "dark"
      server_theme(input, session, cfg)
    },
    {
      # Même précaution ignoreInit que le test précédent.
      session$setInputs(dark_mode_toggle = 0)   # état initial (avalé par ignoreInit)
      session$setInputs(dark_mode_toggle = 1)   # clic effectif

      expect_equal(session$userData$dark_mode_applied, "light") # bascule appliquée
      expect_false(set_called)                                  # aucune persistance en local
    }
  )
})

test_that("server_theme : au login, la préférence sauvegardée est lue", {
  # La restauration s'exécute quand user_auth() est non-NULL (ici dès l'init,
  # ignoreNULL = TRUE). On vérifie l'effet SYNCHRONE robuste : la préférence est
  # lue. La pose de data-bs-theme et le déverrouillage du toggle se font dans un
  # session$onFlushed() (testé manuellement en intégration, pas ici).
  cfg       <- cfg_theme("s3")
  ua        <- mock_reactiveval("alice")   # non-NULL à l'init → déclenche la restauration
  pref_read <- FALSE

  local_mocked_bindings(
    get_user_config = function(session) {
      pref_read <<- TRUE
      list(protegr2 = list(dark_mode = "light"))
    }
  )

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info <- list(user_auth = ua)
      server_theme(input, session, cfg)
    },
    {
      session$flushReact()          # force l'exécution de l'observeEvent d'init
      expect_true(pref_read)        # la préférence dark/light a bien été lue
    }
  )
})

test_that("server_theme : rien ne se déclenche si light_dark est désactivé", {
  # light_dark = FALSE → req(isTRUE(...)) coupe la restauration : aucune lecture.
  cfg       <- list(protegR2 = list(light_dark = FALSE, user_config_backend = "s3"))
  ua        <- mock_reactiveval("alice")
  pref_read <- FALSE

  local_mocked_bindings(
    get_user_config = function(session) { pref_read <<- TRUE; list() }
  )

  shiny::testServer(
    function(input, output, session) {
      session$userData$user_info <- list(user_auth = ua)
      server_theme(input, session, cfg)
    },
    {
      session$flushReact()
      expect_false(pref_read)       # light_dark désactivé → pas de lecture
    }
  )
})
