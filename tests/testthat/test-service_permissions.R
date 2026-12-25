# Tests du système de permissions (permissions.R).
# has_permission / assert_permission / .insert_permission sont pures (sans mock).
# build_user_permissions touche la DB → mock glue_sql / DBI / s3db.

# Fixture : structure config_user typique.
config_user_fixture <- function() {
  list(
    pkgA = list(
      mod1 = list(can_view = TRUE, can_edit = FALSE)   # can_delete absent (NULL)
    )
  )
}

# ── has_permission() ──────────────────────────────────────────────────────────

test_that("has_permission : TRUE si la permission est accordée", {
  expect_true(has_permission(config_user_fixture(), "pkgA", "mod1", "can_view"))
})

test_that("has_permission : FALSE si explicitement refusée", {
  expect_false(has_permission(config_user_fixture(), "pkgA", "mod1", "can_edit"))
})

test_that("has_permission : FALSE si la clé est absente (default deny)", {
  cfg <- config_user_fixture()
  expect_false(has_permission(cfg, "pkgA", "mod1", "can_delete"))  # permission absente
  expect_false(has_permission(cfg, "pkgA", "modX", "can_view"))    # module absent
  expect_false(has_permission(cfg, "pkgX", "mod1", "can_view"))    # package absent
})

# ── assert_permission() ───────────────────────────────────────────────────────

test_that("assert_permission : retourne TRUE (invisible) si accordée", {
  cfg <- config_user_fixture()
  expect_true(assert_permission(cfg, "pkgA", "mod1", "can_view"))
  expect_invisible(assert_permission(cfg, "pkgA", "mod1", "can_view"))
})

test_that("assert_permission : lève une erreur si refusée", {
  cfg <- config_user_fixture()
  expect_error(
    assert_permission(cfg, "pkgA", "mod1", "can_edit"),
    "Permission refus"
  )
})

# ── .insert_permission() ──────────────────────────────────────────────────────

test_that(".insert_permission insère une clé plate dans la structure imbriquée", {
  res <- .insert_permission(list(), key = "a.b.c", value = TRUE)
  expect_true(res$a$b$c)
})

test_that(".insert_permission écrase une valeur existante (override)", {
  res <- .insert_permission(list(), key = "a.b.c", value = TRUE)
  res <- .insert_permission(res,    key = "a.b.c", value = FALSE)
  expect_false(res$a$b$c)
})

test_that(".insert_permission ignore les clés mal formées (pas 3 segments)", {
  expect_equal(.insert_permission(list(), key = "a.b",     value = TRUE), list())
  expect_equal(.insert_permission(list(), key = "a.b.c.d", value = TRUE), list())
})

# ── build_user_permissions() — précédence override > groupe ───────────────────

test_that("build_user_permissions : les overrides individuels priment sur les groupes", {
  call_n <- 0L

  # glue_sql a besoin d'une vraie connexion DBI pour quoter → on le neutralise.
  local_mocked_bindings(glue_sql = function(..., .con = NULL) "fake-sql", .package = "glue")

  # dbGetQuery dispatché par ordre d'appel : 1) permissions de groupe, 2) protegr2_user_id.
  local_mocked_bindings(
    dbGetQuery = function(conn, statement, ...) {
      call_n <<- call_n + 1L
      if (call_n == 1L) {
        data.frame(
          permission_key = c("pkgA.mod1.can_view", "pkgA.mod1.can_edit"),
          is_granted     = c(TRUE, TRUE),
          stringsAsFactors = FALSE
        )
      } else {
        data.frame(protegr2_user_id = 42L)
      }
    },
    .package = "DBI"
  )

  # Override : refuse can_view (que le groupe accordait).
  local_mocked_bindings(
    db_get_user_config = function(con, user_id, schema) list("pkgA.mod1.can_view" = FALSE),
    .package = "s3db"
  )

  cfg <- build_user_permissions(con = fake_pool(), personnel_id = 3L)

  expect_false(has_permission(cfg, "pkgA", "mod1", "can_view"))  # override FALSE l'emporte
  expect_true(has_permission(cfg, "pkgA", "mod1", "can_edit"))   # groupe TRUE conservé
})
