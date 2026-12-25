# Tests des helpers de cookie (fonctions pures, sans S3 ni réactivité Shiny).
# Format du cookie : "{userID}__{token}" (voir helpers_cookie.R, correction 0.2/P5).
# Ces fonctions sont internes (@noRd) mais accessibles directement dans les tests
# du package (testthat charge le namespace).

# ── make_cookie_value() ───────────────────────────────────────────────────────

test_that("make_cookie_value assemble userID et token avec le délimiteur '__'", {
  expect_equal(make_cookie_value("3", "abc-123"), "3__abc-123")
})

test_that("make_cookie_value accepte un userID entier (coercition en chaîne)", {
  # valid_user$userID est un entier ; paste0() le convertit en '3'.
  expect_equal(make_cookie_value(3L, "abc"), "3__abc")
})

# ── parse_cookie_value() ──────────────────────────────────────────────────────

test_that("parse_cookie_value décompose un cookie au format {userID}__{token}", {
  expect_equal(
    parse_cookie_value("3__abc-123"),
    list(user_id = "3", token = "abc-123")
  )
})

test_that("parse_cookie_value retourne NULL si le cookie est absent ou vide", {
  expect_null(parse_cookie_value(NULL))
  expect_null(parse_cookie_value(""))
})

test_that("parse_cookie_value retourne NULL pour l'ancien format (token seul, sans '__')", {
  # Migration gracieuse : un ancien cookie sans '__' → NULL → re-login manuel.
  expect_null(parse_cookie_value("abc-123-sans-delimiteur"))
})

test_that("parse_cookie_value retourne NULL si plus de deux segments (défensif)", {
  # Un token ne contient jamais '__' (UUID), donc 3 segments = cookie malformé.
  expect_null(parse_cookie_value("3__a__b"))
})

# ── Aller-retour make → parse ─────────────────────────────────────────────────

test_that("parse_cookie_value inverse make_cookie_value (round-trip)", {
  # Token de type UUID v4 : contient des tirets mais jamais de '__'.
  token <- "550e8400-e29b-41d4-a716-446655440000"
  raw   <- make_cookie_value("7", token)

  expect_equal(parse_cookie_value(raw), list(user_id = "7", token = token))
})
