# Tests de l'orchestration login/logout (service_auth.R).
#
# perform_login mute session$userData$user_info en place → on utilise
# make_env_session() (session basée sur des environnements). Voir helper-protegR2.R.

# ── perform_login() ───────────────────────────────────────────────────────────

test_that("perform_login (local) renseigne user_info et délègue à cookie_set_user", {
  seed_local_sessions(list())
  captured_cookie <- NULL

  # cookie_set_user (appelé par perform_login) → on mocke ses effets de bord.
  local_mocked_bindings(
    get_fingerprint = function(input) list(fingerprint = "fp-abc"),
    set_cookie = function(cookie_name, cookie_value, expiration) {
      captured_cookie <<- cookie_value
      invisible(NULL)
    }
  )

  sess <- make_env_session("local")
  vu   <- list(inactivity_delay = 30, username = "alice", userID = 7L, role = "admin")

  perform_login(valid_user = vu, token_value = "tok1", input = NULL, session = sess)

  # 1. user_info renseigné
  expect_equal(sess$userData$user_info$token_value, "tok1")
  expect_equal(sess$userData$user_info$valid_user()$username, "alice")
  expect_equal(sess$userData$user_info$user_role(), "admin")

  # 2. délégation à cookie_set_user : session persistée en local + cookie posé
  expect_true(has_token("tok1"))
  expect_equal(captured_cookie, "7__tok1")
})

# ── perform_logout() ──────────────────────────────────────────────────────────

test_that("perform_logout (local) supprime le token courant + les expirés, garde les autres", {
  sess <- make_env_session("local")
  sess$userData$user_info$token_value <- "tok_courant"
  sess$user <- "alice"
  sess$userData$user_info$valid_user(list(username = "alice"))
  sess$userData$user_info$user_auth("alice")
  sess$userData$user_info$auth_status("in")

  install_global_sessions(sess)
  seed_local_sessions(list(
    tok_courant = list(username = "alice", expiration = Sys.time() + 3600),
    tok_expire  = list(username = "bob",   expiration = Sys.time() - 10),
    tok_actif   = list(username = "carol", expiration = Sys.time() + 3600)
  ))

  local_mocked_bindings(cookie_remove_user = function(session) invisible(NULL))

  perform_logout(sess)

  expect_false(has_token("tok_courant"))   # token courant supprimé
  expect_false(has_token("tok_expire"))    # token expiré nettoyé
  expect_true(has_token("tok_actif"))      # carol (actif, autre user) gardé

  # état de session réinitialisé
  expect_null(sess$user)
  expect_null(sess$userData$user_info$valid_user())
  expect_null(sess$userData$user_info$user_auth())
  expect_equal(sess$userData$user_info$auth_status(), "out")   # P4
})

test_that("perform_logout (postgres) DELETE le token courant et les expirés", {
  sess <- make_env_session("postgres", pool = fake_pool())
  sess$userData$user_info$token_value <- "tok_courant"
  sess$user <- "alice"
  sess$userData$user_info$user_auth("alice")
  sess$userData$user_info$auth_status("in")

  install_global_sessions(sess)

  captured_sql <- NULL; captured_params <- NULL
  local_mocked_bindings(cookie_remove_user = function(session) invisible(NULL))
  local_mocked_bindings(
    dbExecute = function(conn, statement, params = NULL) {
      captured_sql <<- statement; captured_params <<- params; 1L
    },
    .package = "DBI"
  )

  perform_logout(sess)

  expect_match(captured_sql, "DELETE FROM protegr2.sessions")
  expect_match(captured_sql, "expiration < NOW\\(\\)")   # nettoyage des expirés
  expect_equal(captured_params, list("tok_courant"))
  expect_equal(sess$userData$user_info$auth_status(), "out")
})

test_that("perform_logout (S3) supprime par clé réelle le token courant + les expirés", {
  sess <- make_env_session("s3")
  sess$userData$user_info$token_value <- "tok_courant"
  sess$user <- "alice"
  sess$userData$user_info$user_auth("alice")
  sess$userData$user_info$auth_status("in")

  install_global_sessions(sess)

  deleted <- character(0)
  local_mocked_bindings(cookie_remove_user = function(session) invisible(NULL))
  local_mocked_bindings(
    s3list_HL = function(prefix) list(
      list(Key = "session/7__tok_courant.rds"),
      list(Key = "session/8__tok_expire.rds"),
      list(Key = "session/9__tok_actif.rds")
    ),
    s3readRDS_HL = function(object, main_folder = TRUE) {
      db <- list(
        "session/7__tok_courant.rds" = data.frame(token_value = "tok_courant", expiration = Sys.time() + 3600),
        "session/8__tok_expire.rds"  = data.frame(token_value = "tok_expire",  expiration = Sys.time() - 10),
        "session/9__tok_actif.rds"   = data.frame(token_value = "tok_actif",   expiration = Sys.time() + 3600)
      )
      db[[object]]
    },
    s3delete_HL = function(object, main_folder = TRUE) { deleted <<- c(deleted, object); invisible(NULL) }
  )

  perform_logout(sess)

  # supprime par clé S3 réelle : le token courant + l'expiré, pas l'actif d'un autre user
  expect_setequal(deleted, c("session/7__tok_courant.rds", "session/8__tok_expire.rds"))
  expect_equal(sess$userData$user_info$auth_status(), "out")
})

# ── increment_failures() (garde brute force, extraite en D.2) ─────────────────

# config_global minimal avec les seuils de sécurité.
cfg_security <- function(max = 5, lockout = 30) {
  list(protegR2 = list(security = list(
    max_login_attempts = max,
    lockout_duration_s = lockout
  )))
}

test_that("increment_failures incrémente le compteur sans verrou sous le seuil", {
  res <- increment_failures(list(count = 2, locked_until = NULL), cfg_security(max = 5))
  expect_equal(res$count, 3)
  expect_null(res$locked_until)
})

test_that("increment_failures déclenche le verrou au seuil", {
  res <- increment_failures(list(count = 4, locked_until = NULL), cfg_security(max = 5, lockout = 30))
  expect_equal(res$count, 5)
  expect_s3_class(res$locked_until, "POSIXct")
  expect_true(res$locked_until > Sys.time())
})

test_that("increment_failures utilise les défauts (%||%) si security absent", {
  # config sans protegR2$security → max = 5, lockout = 30 par défaut → 5 >= 5 verrouille.
  res <- increment_failures(list(count = 4, locked_until = NULL), list())
  expect_equal(res$count, 5)
  expect_true(res$locked_until > Sys.time())
})

# ── check_host_access() (garde host restreint, extraite en D.2) ───────────────

# config_global pour les hosts restreints ; override force le host courant.
cfg_hosts <- function(restricted = NULL, override = NULL) {
  list(protegR2 = list(security = list(
    restricted_hosts = restricted,
    override_host    = override
  )))
}

# session minimale (clientData) — inutilisée quand override_host est fourni.
client_session <- function(hostname = "app.com", pathname = "/") {
  list(clientData = list(url_hostname = hostname, url_pathname = pathname))
}

test_that("check_host_access : accès libre si aucun host restreint", {
  expect_true(check_host_access(
    list(role = "user"), cfg_hosts(restricted = NULL), client_session(), identity
  ))
})

test_that("check_host_access : accès libre si le host courant n'est pas restreint", {
  cfg <- cfg_hosts(restricted = c("staging.com/"), override = "app.com/")
  expect_true(check_host_access(list(role = "user"), cfg, client_session(), identity))
})

test_that("check_host_access : le rôle dev passe toujours sur un host restreint", {
  cfg <- cfg_hosts(restricted = c("staging.com/"), override = "staging.com/")
  expect_true(check_host_access(list(role = "dev"), cfg, client_session(), identity))
})

test_that("check_host_access : dev_access = TRUE passe sur un host restreint", {
  cfg <- cfg_hosts(restricted = c("staging.com/"), override = "staging.com/")
  expect_true(check_host_access(
    list(role = "user", dev_access = TRUE), cfg, client_session(), identity
  ))
})

test_that("check_host_access : refus + alerte si host restreint sans dev_access", {
  cfg     <- cfg_hosts(restricted = c("staging.com/"), override = "staging.com/")
  alerted <- FALSE
  local_mocked_bindings(
    sendSweetAlert = function(...) { alerted <<- TRUE; invisible(NULL) }
  )

  res <- check_host_access(
    list(role = "user", dev_access = FALSE), cfg, client_session(), identity
  )

  expect_false(res)
  expect_true(alerted)
})
