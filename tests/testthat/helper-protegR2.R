# Helpers partagés par les fichiers de test.
# testthat source automatiquement les fichiers helper-*.R avant les tests.

# ── Sessions locales en mémoire (.local_sessions) ─────────────────────────────

# Vide .local_sessions puis le peuple. Chaque entrée : list(username, expiration, ...).
seed_local_sessions <- function(entries = list()) {
  rm(list = ls(.local_sessions), envir = .local_sessions)
  for (tok in names(entries)) .local_sessions[[tok]] <- entries[[tok]]
}

# Présence d'un token dans .local_sessions (inherits = FALSE : pas de remontée aux parents).
has_token <- function(tok) exists(tok, envir = .local_sessions, inherits = FALSE)

# ── Faux reactiveVal : val() lit, val(x) écrit (comme shiny::reactiveVal) ──────

mock_reactiveval <- function(initial = NULL) {
  val <- initial
  function(x) {
    if (missing(x)) return(val)
    val <<- x
    invisible(x)
  }
}

# ── Fausse session basée sur des ENVIRONNEMENTS ───────────────────────────────
#
# Nécessaire quand le code mute `session$userData$user_info$champ <- x` en place :
# un objet session Shiny est un environnement (sémantique de référence), pas une
# liste copiée par valeur. Les reactiveVal sont simulés par mock_reactiveval().
make_env_session <- function(backend = "local", pool = NULL) {
  user_info <- new.env(parent = emptyenv())
  user_info$token_value <- NULL
  user_info$valid_user  <- mock_reactiveval()
  user_info$user_role   <- mock_reactiveval()
  user_info$user_auth   <- mock_reactiveval()
  user_info$auth_status <- mock_reactiveval("checking")

  userData <- new.env(parent = emptyenv())
  userData$user_info     <- user_info
  userData$config_global <- list(protegR2 = list(
    user_config_backend = backend,
    cookie_name         = "protegr2_cookie"
  ))
  userData$pool <- pool

  session <- new.env(parent = emptyenv())
  session$userData <- userData
  session$user     <- NULL
  session$token    <- "shiny_tok"
  session
}

# Faux pool postgres (objet non-NULL ; les requêtes DBI sont mockées).
fake_pool <- function() structure(list(), class = "fake_pool")

# ── Global `sessions` requis par perform_logout ───────────────────────────────
#
# perform_logout lit l'environnement global `sessions` (normalement défini dans
# global.R du projet) pour déconnecter les sessions Shiny concurrentes. On y place
# la session courante (sinon le map_dfr sur une liste vide produit un data.frame
# sans colonnes → le filter planterait). Nettoyage programmé à la fin du test.
install_global_sessions <- function(sess, env = parent.frame()) {
  sessions_env <- new.env(parent = emptyenv())
  sessions_env[[sess$token]] <- list(session = sess)
  assign("sessions", sessions_env, envir = globalenv())
  withr::defer(rm(list = "sessions", envir = globalenv()), envir = env)
}
