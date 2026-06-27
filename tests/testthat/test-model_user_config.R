# Tests de la config utilisateur (model_user_config.R) : get_user_config /
# set_user_config sur les 4 backends (none / local / s3 / postgres).
# Lecture seule de la session → une simple liste suffit.

# Session de config : valid_user() renvoie l'utilisateur courant (ou NULL).
config_session <- function(backend = "none", pool = NULL,
                           user = list(username = "alice", userID = 7L)) {
  list(userData = list(
    config_global = list(protegR2 = list(user_config_backend = backend)),
    pool = pool,
    user_info = list(valid_user = function() user)
  ))
}

# ── get_user_config() ─────────────────────────────────────────────────────────

test_that("get_user_config retourne NULL en backend none et local", {
  expect_null(get_user_config(config_session("none")))
  expect_null(get_user_config(config_session("local")))
})

test_that("get_user_config retourne NULL si l'utilisateur n'est pas connecté", {
  expect_null(get_user_config(config_session("s3", user = NULL)))
})

test_that("get_user_config (s3) lit le RDS si le fichier existe", {
  checked <- NULL
  local_mocked_bindings(
    s3exist_HL   = function(object) { checked <<- object; TRUE },
    s3readRDS_HL = function(object) list(protegr2 = list(theme = "dark"))
  )

  res <- get_user_config(config_session("s3"))

  expect_equal(checked, "config_files/config_user/alice.rds")
  expect_equal(res$protegr2$theme, "dark")
})

test_that("get_user_config (s3) retourne list() si le fichier n'existe pas", {
  local_mocked_bindings(
    s3exist_HL   = function(object) FALSE,
    s3readRDS_HL = function(object) stop("ne devrait pas etre lu")
  )

  expect_equal(get_user_config(config_session("s3")), list())
})

test_that("get_user_config (postgres) parse le JSONB en liste R", {
  local_mocked_bindings(
    dbGetQuery = function(conn, statement, params = NULL) {
      data.frame(config_user = '{"protegr2":{"theme":"dark"}}', stringsAsFactors = FALSE)
    },
    .package = "DBI"
  )

  res <- get_user_config(config_session("postgres", pool = fake_pool()))

  expect_equal(res$protegr2$theme, "dark")
})

test_that("get_user_config (postgres) retourne list() si aucune ligne", {
  local_mocked_bindings(
    dbGetQuery = function(conn, statement, params = NULL) data.frame(),
    .package = "DBI"
  )

  expect_equal(get_user_config(config_session("postgres", pool = fake_pool())), list())
})

# ── set_user_config() ─────────────────────────────────────────────────────────

test_that("set_user_config ne fait rien en backend none et local", {
  wrote <- FALSE
  local_mocked_bindings(
    s3saveRDS_HL = function(value, object_name) { wrote <<- TRUE; invisible(NULL) }
  )

  set_user_config(list(x = 1), config_session("none"))
  set_user_config(list(x = 1), config_session("local"))

  expect_false(wrote)
})

test_that("set_user_config (s3) écrit le RDS au bon chemin", {
  saved_value <- NULL; saved_name <- NULL
  local_mocked_bindings(
    s3saveRDS_HL = function(value, object_name) {
      saved_value <<- value; saved_name <<- object_name; invisible(NULL)
    }
  )

  set_user_config(list(protegr2 = list(theme = "dark")), config_session("s3"))

  expect_equal(saved_name, "config_files/config_user/alice.rds")
  expect_equal(saved_value$protegr2$theme, "dark")
})

test_that("set_user_config (postgres) fait un UPDATE avec le JSON + userID", {
  captured_sql <- NULL; captured_params <- NULL
  local_mocked_bindings(
    dbExecute = function(conn, statement, params = NULL) {
      captured_sql <<- statement; captured_params <<- params; 1L
    },
    .package = "DBI"
  )

  set_user_config(list(protegr2 = list(theme = "dark")),
                  config_session("postgres", pool = fake_pool()))

  expect_match(captured_sql, "UPDATE protegr2.config_user")
  expect_match(captured_params[[1]], "theme")   # JSON sérialisé
  expect_equal(captured_params[[2]], 7L)        # userID
})
