# Tests des fonctions de stockage de session (cookie_set_user, cookie_auto_login,
# cookie_validator_delete). Futures candidates pour model_session.R (Phase C).
#
# On commence par le backend "local" (env .local_sessions en mémoire) : aucun
# mock S3/DBI nécessaire. Les backends S3 et postgres viendront ensuite.

# ── Helpers ───────────────────────────────────────────────────────────────────

# Vide .local_sessions puis le peuple. Chaque entrée : list(username, ...).
seed_local_sessions <- function(entries = list()) {
  rm(list = ls(.local_sessions), envir = .local_sessions)
  for (tok in names(entries)) .local_sessions[[tok]] <- entries[[tok]]
}

# Fausse session minimale en backend local — une simple liste suffit :
# cookie_validator_delete n'accède qu'à config_global$...$user_config_backend
# et $pool. Pas besoin d'un vrai objet session Shiny.
local_session <- function() {
  list(userData = list(
    config_global = list(protegR2 = list(user_config_backend = "local")),
    pool = NULL
  ))
}

# Présence d'un token dans .local_sessions (inherits = FALSE : on ne remonte pas
# aux environnements parents).
has_token <- function(tok) exists(tok, envir = .local_sessions, inherits = FALSE)

# ── cookie_validator_delete() — backend local ────────────────────────────────

test_that("supprime toutes les sessions de l'utilisateur ciblé", {
  seed_local_sessions(list(
    tokA = list(username = "alice"),
    tokB = list(username = "bob"),
    tokC = list(username = "alice")
  ))

  cookie_validator_delete("alice", local_session())

  expect_false(has_token("tokA"))
  expect_false(has_token("tokC"))
  expect_true(has_token("tokB"))   # bob intact
})

test_that("except épargne le token courant (correction race condition 0.4)", {
  seed_local_sessions(list(
    tok_old = list(username = "alice"),
    tok_new = list(username = "alice")
  ))

  cookie_validator_delete("alice", local_session(), except = "tok_new")

  expect_false(has_token("tok_old"))  # ancienne session invalidée
  expect_true(has_token("tok_new"))   # session courante épargnée
})

test_that("supprime les sessions de plusieurs utilisateurs à la fois", {
  seed_local_sessions(list(
    tokA = list(username = "alice"),
    tokB = list(username = "bob"),
    tokC = list(username = "carol")
  ))

  cookie_validator_delete(c("alice", "bob"), local_session())

  expect_false(has_token("tokA"))
  expect_false(has_token("tokB"))
  expect_true(has_token("tokC"))   # carol intacte
})

test_that("ne supprime rien si aucune session ne correspond", {
  seed_local_sessions(list(
    tokA = list(username = "alice")
  ))

  cookie_validator_delete("inconnu", local_session())

  expect_true(has_token("tokA"))   # alice intacte
})

# ── cookie_validator_delete() — backend postgres (mock DBI) ──────────────────

# Fausse session postgres : pool non-NULL (dummy), backend "postgres".
pg_session <- function() {
  list(userData = list(
    config_global = list(protegR2 = list(user_config_backend = "postgres")),
    pool = structure(list(), class = "fake_pool")
  ))
}

test_that("postgres : DELETE par username, sans except", {
  captured <- list()
  local_mocked_bindings(
    dbExecute = function(conn, statement, params = NULL) {
      captured[[length(captured) + 1L]] <<- list(sql = statement, params = params)
      1L
    },
    .package = "DBI"
  )

  cookie_validator_delete("alice", pg_session())

  expect_length(captured, 1)
  expect_match(captured[[1]]$sql, "WHERE username = \\$1")
  expect_false(grepl("token_value", captured[[1]]$sql))   # pas de clause except
  expect_equal(captured[[1]]$params, list("alice"))
})

test_that("postgres : except ajoute AND token_value <> $2", {
  captured <- list()
  local_mocked_bindings(
    dbExecute = function(conn, statement, params = NULL) {
      captured[[length(captured) + 1L]] <<- list(sql = statement, params = params)
      1L
    },
    .package = "DBI"
  )

  cookie_validator_delete("alice", pg_session(), except = "tok_new")

  expect_match(captured[[1]]$sql, "token_value <> \\$2")
  expect_equal(captured[[1]]$params, list("alice", "tok_new"))
})

# ── cookie_validator_delete() — backend S3 (mock s3db) ───────────────────────

# Fausse session S3 : backend "s3", pas de pool.
s3_session <- function() {
  list(userData = list(
    config_global = list(protegR2 = list(user_config_backend = "s3")),
    pool = NULL
  ))
}

test_that("S3 : suppression ciblée par préfixe userID, épargne le token courant", {
  listed_prefix <- NULL
  deleted       <- character(0)

  local_mocked_bindings(
    s3list_HL = function(prefix) {
      listed_prefix <<- prefix
      # Deux sessions de l'utilisateur 7 (clés au format session/{userID}__{token}.rds).
      list(
        list(Key = "session/7__tok_old.rds"),
        list(Key = "session/7__tok_new.rds")
      )
    },
    s3delete_HL = function(object, main_folder = TRUE) {
      deleted <<- c(deleted, object)
      invisible(NULL)
    }
  )

  cookie_validator_delete("alice", s3_session(), except = "tok_new", user_ids = 7L)

  expect_equal(listed_prefix, "session/7__")          # liste par préfixe userID (0.2)
  expect_equal(deleted, "session/7__tok_old.rds")     # tok_new épargné (except)
})

# ── cookie_set_user() + cookie_auto_login() — cycle de vie en local ──────────

# Fausse session complète pour le cycle de vie (backend local).
# valid_user est une FONCTION (comme le reactiveVal réel, appelé valid_user()).
fake_session <- function() {
  list(userData = list(
    user_info = list(
      token_value = "tok1",
      valid_user  = function() list(inactivity_delay = 30, username = "alice", userID = 7L)
    ),
    config_global = list(protegR2 = list(
      user_config_backend = "local",
      cookie_name         = "protegr2_cookie"
    )),
    pool = NULL
  ))
}

test_that("cookie_set_user (local) écrit la session en mémoire + pose le cookie {userID}__{token}", {
  seed_local_sessions(list())   # cache vide
  captured_cookie <- NULL

  local_mocked_bindings(
    get_fingerprint = function(input) list(fingerprint = "fp-abc"),
    set_cookie = function(cookie_name, cookie_value, expiration) {
      captured_cookie <<- cookie_value
      invisible(NULL)
    }
  )

  cookie_set_user(input = NULL, session = fake_session())

  expect_true(has_token("tok1"))
  s <- .local_sessions[["tok1"]]
  expect_equal(s$username, "alice")
  expect_equal(s$finger_print, "fp-abc")
  expect_equal(captured_cookie, "7__tok1")   # cookie au format {userID}__{token}
})

test_that("aller-retour cookie_set_user -> cookie_auto_login (local) restaure la session", {
  seed_local_sessions(list())
  captured_cookie <- NULL
  sess <- fake_session()

  local_mocked_bindings(
    get_fingerprint = function(input) list(fingerprint = "fp-abc"),
    set_cookie = function(cookie_name, cookie_value, expiration) {
      captured_cookie <<- cookie_value
      invisible(NULL)
    }
  )
  cookie_set_user(input = NULL, session = sess)

  # get_cookie (namespacé cookies::) renvoie le cookie qu'on vient de poser.
  local_mocked_bindings(get_cookie = function(...) captured_cookie, .package = "cookies")
  res <- cookie_auto_login(input = NULL, session = sess)

  expect_s3_class(res, "data.frame")
  expect_equal(nrow(res), 1)
  expect_equal(res$username, "alice")
  expect_equal(res$token_value, "tok1")
})

test_that("cookie_auto_login rejette si le fingerprint ne correspond pas (sécurité)", {
  seed_local_sessions(list(
    tok1 = list(username = "alice", expiration = Sys.time() + 3600, finger_print = "fp-REEL")
  ))

  local_mocked_bindings(get_fingerprint = function(input) list(fingerprint = "fp-ATTAQUANT"))
  local_mocked_bindings(get_cookie = function(...) "7__tok1", .package = "cookies")

  expect_null(cookie_auto_login(input = NULL, session = fake_session()))
})

test_that("cookie_auto_login rejette une session expirée", {
  seed_local_sessions(list(
    tok1 = list(username = "alice", expiration = Sys.time() - 10, finger_print = "fp-abc")
  ))

  local_mocked_bindings(get_fingerprint = function(input) list(fingerprint = "fp-abc"))
  local_mocked_bindings(get_cookie = function(...) "7__tok1", .package = "cookies")

  expect_null(cookie_auto_login(input = NULL, session = fake_session()))
})

test_that("cookie_auto_login retourne NULL pour un cookie ancien format (token seul)", {
  # Pas de '__' → parse_cookie_value renvoie NULL → abandon avant tout accès session.
  local_mocked_bindings(get_cookie = function(...) "tok-sans-delimiteur", .package = "cookies")

  expect_null(cookie_auto_login(input = NULL, session = fake_session()))
})
