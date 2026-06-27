# Tests du cache de users_auth.rds (étape 2 / P5).
# Les appels S3 (s3db) sont mockés via local_mocked_bindings() → aucun réseau.
# Nécessite testthat >= 3.1.x (local_mocked_bindings).

# ── Helpers de test ───────────────────────────────────────────────────────────

# Remet le cache package-level à zéro avant chaque test (sinon contamination,
# car .users_auth_cache persiste entre les tests dans le même processus).
reset_users_auth_cache <- function() {
  .users_auth_cache$data       <- NULL
  .users_auth_cache$fetched_at <- NULL
}

# config_global minimal pour piloter backend + TTL.
fake_config <- function(backend = "s3", ttl = 30) {
  list(protegR2 = list(
    user_config_backend = backend,
    security = list(users_auth_cache_ttl_s = ttl)
  ))
}

# ── read_users_auth_cached() ──────────────────────────────────────────────────

test_that("mode local : lit config_global, ne touche jamais S3", {
  reset_users_auth_cache()
  cfg <- fake_config(backend = "local")
  cfg$protegR2$local_users_auth <- data.frame(userID = 1L, username = "u1")

  called <- 0L
  local_mocked_bindings(
    s3readRDS_HL = function(object) { called <<- called + 1L; data.frame() }
  )

  res <- read_users_auth_cached(cfg)
  expect_equal(res$username, "u1")
  expect_equal(called, 0L)
})

test_that("1er appel lit S3 + met en cache ; 2e appel dans le TTL ne relit pas", {
  reset_users_auth_cache()
  cfg     <- fake_config(backend = "s3", ttl = 30)
  fake_df <- data.frame(userID = 1L, username = "alice")

  called <- 0L
  local_mocked_bindings(
    s3readRDS_HL = function(object) { called <<- called + 1L; fake_df }
  )

  r1 <- read_users_auth_cached(cfg)
  r2 <- read_users_auth_cached(cfg)

  expect_equal(r1$username, "alice")
  expect_equal(r2$username, "alice")
  expect_equal(called, 1L)   # une seule lecture S3 malgré deux appels
})

test_that("cache périmé (âge > TTL) : relecture S3", {
  reset_users_auth_cache()
  cfg <- fake_config(backend = "s3", ttl = 30)

  called <- 0L
  local_mocked_bindings(
    s3readRDS_HL = function(object) {
      called <<- called + 1L
      data.frame(userID = 1L, username = "bob")
    }
  )

  read_users_auth_cached(cfg)                          # 1re lecture → cache frais
  .users_auth_cache$fetched_at <- Sys.time() - 100     # simule un cache vieux de 100s
  read_users_auth_cached(cfg)                          # > TTL → doit relire

  expect_equal(called, 2L)
})

# ── write_users_auth() ────────────────────────────────────────────────────────

test_that("write_users_auth écrit sur S3 et rafraîchit le cache (read sans S3 ensuite)", {
  reset_users_auth_cache()
  cfg <- fake_config(backend = "s3", ttl = 30)

  saved       <- NULL
  read_called <- 0L
  local_mocked_bindings(
    s3saveRDS_HL = function(value, object_name) { saved <<- value; invisible(NULL) },
    s3readRDS_HL = function(object) { read_called <<- read_called + 1L; stop("S3 ne devrait pas être lu") }
  )

  new_df <- data.frame(userID = 1L, username = "carol")
  write_users_auth(new_df)

  expect_equal(saved$username, "carol")   # bien persisté sur S3

  # Le cache contient désormais new_df → une lecture ne doit PAS toucher S3.
  res <- read_users_auth_cached(cfg)
  expect_equal(res$username, "carol")
  expect_equal(read_called, 0L)
})
