# ══════════════════════════════════════════════════════════════════════════════
# users_auth_cache.R
# ══════════════════════════════════════════════════════════════════════════════
#
# Cache mémoire de users_auth.rds — réduction de latence au démarrage (étape 2).
#
# Problème : users_auth.rds vit toujours sur S3 (source de vérité de l'auth, quel
# que soit le backend). Il est lu à CHAQUE auto-login (refresh / nouvel onglet /
# reconnexion) → un GET S3 ~100-300ms à chaque rafraîchissement, même sur le
# backend postgres. C'est la latence dominante d'un refresh.
#
# Solution : un cache au niveau du processus (comme .local_sessions), avec
# write-through update — TOUTE écriture passe par write_users_auth(), qui écrit
# sur S3 PUIS met à jour le cache avec la donnée fraîche. Conséquence en
# mono-process : le cache est toujours correct (chaque modif admin/self le
# rafraîchit) ET l'auto-login ne touche plus S3.
#
# Asymétrie volontaire (sécurité) :
#   - auto-login        → read_users_auth_cached() (path fréquent, non-critique :
#                         l'utilisateur est déjà authentifié)
#   - login manuel      → lecture S3 directe, JAMAIS le cache (path critique :
#                         vérif mot de passe + compte actif ; reste toujours frais)
#
# Le TTL n'est qu'un filet : en mono-process où toutes les écritures passent par
# write_users_auth(), il n'agit jamais. Il ne sert qu'en multi-process (un autre
# process écrit) ou pour une édition hors-app (réécriture directe du .rds sur S3).
# ══════════════════════════════════════════════════════════════════════════════


# ── Cache au niveau du package ────────────────────────────────────────────────
# Environnement partagé entre toutes les sessions Shiny du même processus R.
# Deux clés : $data (le data.frame users_auth) et $fetched_at (POSIXct).
# Vidé au restart du processus → rechargé depuis S3 au 1er accès.
.users_auth_cache <- new.env(parent = emptyenv())


#' Lire users_auth.rds avec cache (path auto-login)
#'
#' @description
#' Retourne la table des utilisateurs. Mode local → directement depuis
#' config_global (déjà en mémoire). Sinon → cache mémoire si frais (âge < TTL),
#' sinon GET S3 + mise en cache.
#'
#' À n'utiliser QUE sur le path auto-login. Le login manuel doit lire S3
#' directement (donnée critique, toujours fraîche).
#'
#' @param config_global Configuration globale (backend + TTL).
#'
#' @importFrom s3db s3readRDS_HL
#' @importFrom rlang %||%
#'
#' @noRd
read_users_auth_cached <- function(config_global) {

  backend <- config_global$protegR2$user_config_backend %||% "none"

  # Mode local : table en mémoire dans config_global, jamais sur S3 → pas de cache.
  if (backend == "local") {
    return(config_global$protegR2$local_users_auth)
  }

  # TTL configurable (défaut 30s). Filet pour le multi-process / éditions hors-app.
  max_age_s <- config_global$protegR2$security$users_auth_cache_ttl_s %||% 30
  now       <- Sys.time()

  cached     <- .users_auth_cache$data
  fetched_at <- .users_auth_cache$fetched_at

  fresh <- !is.null(cached) && !is.null(fetched_at) &&
    as.numeric(difftime(now, fetched_at, units = "secs")) < max_age_s

  if (fresh) return(cached)

  # Cache absent ou périmé → GET S3 + mise en cache.
  df <- s3readRDS_HL(object = "config_files/users_auth.rds")
  .users_auth_cache$data       <- df
  .users_auth_cache$fetched_at <- now
  df
}


#' Écrire users_auth.rds sur S3 et rafraîchir le cache (point d'écriture unique)
#'
#' @description
#' Point d'écriture UNIQUE de users_auth.rds. Écrit sur S3 puis met à jour le
#' cache mémoire avec la donnée fraîche (write-through). Toute modification —
#' admin (création, rôle, activation, permissions) ou self-service (changement de
#' mot de passe) — doit passer par ici pour que l'auto-login voie immédiatement
#' la nouvelle donnée. Garantit la cohérence par construction : aucun chemin
#' d'écriture ne peut "oublier" de rafraîchir le cache.
#'
#' @param df data.frame users_auth complet à persister.
#'
#' @return `df` (invisible).
#'
#' @importFrom s3db s3saveRDS_HL
#'
#' @noRd
write_users_auth <- function(df) {
  s3saveRDS_HL(value = df, object_name = "config_files/users_auth.rds")
  .users_auth_cache$data       <- df
  .users_auth_cache$fetched_at <- Sys.time()
  invisible(df)
}
