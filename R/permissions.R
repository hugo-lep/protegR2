# ══════════════════════════════════════════════════════════════════════════════
# permissions.R
# ══════════════════════════════════════════════════════════════════════════════
#
# Couche d'ACCÈS aux données du système de permissions (étape 1 du roadmap).
#
# Rôle : fournir des fonctions génériques de lecture/écriture des deux tables de
# permissions, quel que soit le backend configuré (`postgres` / `s3` / `local`).
# C'est la « couche données » : aucune logique métier ici, uniquement du stockage.
# Le moteur (build_user_permissions, étape 2) et l'UI admin (étape 8) consommeront
# ces fonctions — ils ne touchent jamais directement la DB ni S3.
#
# Les deux tables manipulées :
#   group_permissions  : les ACCORDS — quel groupe a accès à quelle clé
#                        (group_name, package, module, permission). PK composite.
#   group_members      : les MEMBRES — quel userID appartient à quel groupe
#                        (group_name, user_id). On stocke l'ID (stable), PAS le
#                        username (corrigeable) — le lien username↔userID est
#                        résolu par l'appelant via users_auth.rds.
#
# Choix de conception :
#   - `group_permissions` stocke UNIQUEMENT les accords accordés (default-deny) :
#     pas de colonne "access", une ligne = un accord. Une clé absente = refusé.
#   - Unicité : un groupe ne peut pas avoir deux fois le même accord (PK composite
#     en postgres / distinct en s3). Modifier un accord = upsert (remplace l'ancien).
#   - `group_members` stocke `user_id` (stable), cohérent avec users_auth$userID.
#   - Représentation en mémoire : data.frame (comme users_auth) pour un filtrage
#     simple et une sérialisation RDS naturelle.
# ══════════════════════════════════════════════════════════════════════════════


# ── Cache mémoire (backend s3) ────────────────────────────────────────────────
#
# Même pattern que users_auth (model_users_auth.R) : en s3, les deux tables vivent
# dans un fichier RDS global chacune. Pour éviter de relire S3 à chaque appel
# (notamment à chaque build_user_permissions, étape 2), on garde un cache mémoire
# write-through : toute écriture passe par un point unique qui écrit sur S3 PUIS
# met à jour le cache. En mono-process, le cache est donc toujours correct.
#
# Deux environnements séparés : un par table.
#   $data      : le data.frame complet de la table (NULL si jamais lu)
#
# Pas de TTL ici (contrairement à users_auth) : le cache des permissions est
# **invalide par écriture** — toute écriture passe par le write-through qui remplace
# $data par la donnée fraîche. Donc en mono-process le cache est TOUJOURS correct,
# et on ne relit S3 qu'une seule fois (au premier accès, quand $data est NULL).
# Pas besoin de re-lire S3 périodiquement : les permissions sont reconstruites à
# chaque login (build_user_permissions), et un admin modifie via l'UI (écriture →
# write-through). Un TTL n'apporterait qu'une complexité inutile ici.
#
# Limite assumée : concurrence d'écriture sur un même fichier RDS. Acceptable pour
# le mode s3 (petits/moyens projets, admin unique). Les gros projets utilisent
# postgres où l'atomicité est gérée par la DB.
.permissions_cache_gp <- new.env(parent = emptyenv())
.permissions_cache_gm <- new.env(parent = emptyenv())


# ── Chemins S3 des fichiers RDS (une table = un fichier global) ───────────────
.permissions_s3_path_gp <- "config_files/permissions/group_permissions.rds"
.permissions_s3_path_gm <- "config_files/permissions/group_members.rds"


# ── Helpers internes : lire / écrire les tables par backend ───────────────────
#
# Chaque helper retourne un data.frame. Les fonctions publiques (gp_*, gm_*)
# se chargent du routage backend et n'appellent que ces helpers spécialisés.

# Lire la table group_permissions selon le backend.
#   - local    : données en mémoire dans config_global (read-only, jamais d'écriture)
#   - s3       : cache write-through (S3 si cache vide/périmé)
#   - postgres : requête SELECT complète (pour list_all) — les lectures ciblées
#                (par groupe/user) sont optimisées par des fonctions dédiées.
#   - none     : table vide (permissions désactivées)
.permissions_read_gp <- function(config_global, pool) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "local") {
    # Mode local : les tables sont injectées dans config_global par
    # protegR2_local_config(). Lecture seule (aucune écriture en local).
    return(config_global$protegR2$local_group_permissions %||% data.frame())

  } else if (backend == "s3") {
    # Cache sans TTL : si $data est NULL → GET S3 puis mise en cache (une seule
    # lecture). Ensuite le cache est maintenu par le write-through (toute écriture
    # le remplace par la donnée fraîche) → toujours correct en mono-process.
    if (is.null(.permissions_cache_gp$data)) {
      if (s3db::s3exist_HL(object = .permissions_s3_path_gp)) {
        df <- s3db::s3readRDS_HL(object = .permissions_s3_path_gp)
      } else {
        df <- data.frame()  # fichier pas encore créé → table vide
      }
      .permissions_cache_gp$data <- df
    }
    return(.permissions_cache_gp$data)

  } else if (backend == "postgres" && !is.null(pool)) {
    return(DBI::dbGetQuery(pool, "
      SELECT group_name, package, module, permission
      FROM protegr2.group_permissions
    "))

  } else {
    # backend == "none" (ou postgres sans pool) → permissions désactivées
    return(data.frame())
  }
}


# Écrire (remplacer intégralement) la table group_permissions.
# Utilisé par les fonctions d'écriture s3 (upsert/delete) : on lit la table,
# on modifie le data.frame en mémoire, puis on persiste le tout via ce point
# unique (write-through). En postgres, on passe par des requêtes SQL ciblées
# (voir gp_upsert_grant / gp_delete_grant), pas par ce helper.
.permissions_write_gp <- function(config_global, pool, df) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "s3") {
    # Écriture sur S3 PUIS mise à jour du cache (write-through) → le cache reste
    # correct sans TTL. local : read-only → pas d'écriture (voulu).
    # postgres : géré par requêtes SQL ciblées, pas ici.
    s3db::s3saveRDS_HL(value = df, object_name = .permissions_s3_path_gp)
    .permissions_cache_gp$data <- df
  }

  invisible(df)
}


# Lire la table group_members selon le backend (même logique que group_permissions).
.permissions_read_gm <- function(config_global, pool) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "local") {
    return(config_global$protegR2$local_group_members %||% data.frame())

  } else if (backend == "s3") {
    # Même logique sans TTL que group_permissions : lecture S3 unique au 1er accès,
    # puis cache maintenu par le write-through.
    if (is.null(.permissions_cache_gm$data)) {
      if (s3db::s3exist_HL(object = .permissions_s3_path_gm)) {
        df <- s3db::s3readRDS_HL(object = .permissions_s3_path_gm)
      } else {
        df <- data.frame()
      }
      .permissions_cache_gm$data <- df
    }
    return(.permissions_cache_gm$data)

  } else if (backend == "postgres" && !is.null(pool)) {
    return(DBI::dbGetQuery(pool, "
      SELECT group_name, user_id
      FROM protegr2.group_members
    "))

  } else {
    return(data.frame())
  }
}


.permissions_write_gm <- function(config_global, pool, df) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "s3") {
    s3db::s3saveRDS_HL(value = df, object_name = .permissions_s3_path_gm)
    .permissions_cache_gm$data <- df
  }

  invisible(df)
}


# ── Helpers data.frame : normalisation & unicité ──────────────────────────────
#
# En s3, la table est un data.frame : l'unicité (PK composite) doit être
# maintenue par le code (pas par la DB). Ces helpers garantissent que :
#   - les colonnes attendues existent (même si le data.frame est vide)
#   - pas de doublons (distinct sur la PK composite)
.permissions_norm_gp <- function(df) {
  if (is.null(df) || nrow(df) == 0) {
    out <- data.frame(
      group_name = character(),
      package    = character(),
      module     = character(),
      permission = character(),
      stringsAsFactors = FALSE
    )
  } else {
    out <- df[, c("group_name", "package", "module", "permission")]
  }
  # Unicité sur la clé composite (équivalent de la PK postgres).
  unique(out)
}


.permissions_norm_gm <- function(df) {
  if (is.null(df) || nrow(df) == 0) {
    out <- data.frame(
      group_name = character(),
      user_id    = integer(),
      stringsAsFactors = FALSE
    )
  } else {
    out <- df[, c("group_name", "user_id")]
    out$user_id <- as.integer(out$user_id)  # userID est num dans users_auth → on force int
  }
  unique(out)
}


# ══════════════════════════════════════════════════════════════════════════════
# FONCTIONS group_permissions (préfixe gp_)
# ══════════════════════════════════════════════════════════════════════════════


#' Lire les accords d'un groupe de permissions
#'
#' Retourne la liste des accords (package/module/permission) accordés à un groupe
#' donné. En postgres, requête ciblée par `group_name`. En s3/local, filtre le
#' data.frame de la table entière.
#'
#' @param config_global Configuration globale (backend).
#' @param pool Pool postgres (requis uniquement si backend = "postgres", sinon NULL).
#' @param group_name Nom du groupe de permissions.
#'
#' @return data.frame : colonnes `package`, `module`, `permission` (lignes accordées).
#' @noRd
gp_get_group_grants <- function(config_global, pool, group_name) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "postgres" && !is.null(pool)) {
    res <- DBI::dbGetQuery(pool, "
      SELECT package, module, permission
      FROM protegr2.group_permissions
      WHERE group_name = $1
    ", list(group_name))
    return(res)
  }

  # s3 / local : filtre sur la table entière lue via le dispatcher.
  df <- .permissions_read_gp(config_global, pool)
  df <- df[df$group_name == group_name, c("package", "module", "permission"), drop = FALSE]
  rownames(df) <- NULL
  df
}


#' Lire les accords accordés à un utilisateur via TOUS ses groupes
#'
#' Fait la jointure logique : groupes de l'utilisateur (`group_members`) → accords
#' de ces groupes (`group_permissions`). C'est la lecture clé pour
#' `build_user_permissions` (étape 2). Les doublons possibles entre groupes ne
#' sont PAS réduits ici (la réduction OU est la responsabilité du moteur).
#'
#' @param config_global Configuration globale (backend).
#' @param pool Pool postgres (requis si backend = "postgres", sinon NULL).
#' @param user_id Identifiant utilisateur (stable, cf. users_auth$userID).
#'
#' @return data.frame : colonnes `group_name`, `package`, `module`, `permission`.
#' @noRd
gp_get_user_grants <- function(config_global, pool, user_id) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "postgres" && !is.null(pool)) {
    # Jointure group_members → group_permissions en une requête.
    return(DBI::dbGetQuery(pool, "
      SELECT gm.group_name, gp.package, gp.module, gp.permission
      FROM protegr2.group_members gm
      JOIN protegr2.group_permissions gp
        ON gm.group_name = gp.group_name
      WHERE gm.user_id = $1
    ", list(as.integer(user_id))))
  }

  # s3 / local : les deux tables en mémoire, jointure en R.
  members <- .permissions_read_gm(config_global, pool)
  grants  <- .permissions_read_gp(config_global, pool)

  user_groups <- members$group_name[members$user_id == as.integer(user_id)]
  if (length(user_groups) == 0) {
    return(data.frame(
      group_name = character(), package = character(),
      module = character(), permission = character(), stringsAsFactors = FALSE
    ))
  }
  grants[grants$group_name %in% user_groups, , drop = FALSE]
}


#' Ajouter ou remplacer un accord dans un groupe (upsert)
#'
#' Ajoute l'accord `(group_name, package, module, permission)` s'il n'existe pas,
#' le remplace s'il existe déjà (unicité sur la PK composite). En postgres :
#' requête `INSERT ... ON CONFLICT DO NOTHING` (un doublon n'est pas un erreur —
#' l'accord est déjà là). En s3 : upsert sur le data.frame.
#'
#' @param config_global,pool Voir [gp_get_group_grants()].
#' @param group_name,package,module,permission Clé de l'accord (4 composantes).
#'
#' @return `TRUE` (invisible).
#' @noRd
gp_upsert_grant <- function(config_global, pool, group_name, package, module, permission) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "postgres" && !is.null(pool)) {
    DBI::dbExecute(pool, "
      INSERT INTO protegr2.group_permissions (group_name, package, module, permission)
      VALUES ($1, $2, $3, $4)
      ON CONFLICT (group_name, package, module, permission) DO NOTHING
    ", list(group_name, package, module, permission))
    return(invisible(TRUE))
  }

  # s3 : upsert sur le data.frame (unicité maintenue par le code).
  df <- .permissions_read_gp(config_global, pool)
  df <- df[!(df$group_name == group_name &
             df$package    == package &
             df$module     == module &
             df$permission == permission), , drop = FALSE]
  new_row <- data.frame(
    group_name = group_name, package = package,
    module = module, permission = permission, stringsAsFactors = FALSE
  )
  df <- rbind(df, new_row)
  .permissions_write_gp(config_global, pool, .permissions_norm_gp(df))

  # local : read-only → on ignore silencieusement l'écriture.
  invisible(TRUE)
}


#' Retirer un accord d'un groupe
#'
#' Supprime l'accord `(group_name, package, module, permission)`. En postgres :
#' `DELETE`. En s3 : suppression de la ligne dans le data.frame. Sans effet si
#' l'accord n'existe pas.
#'
#' @return `TRUE` (invisible).
#' @noRd
gp_delete_grant <- function(config_global, pool, group_name, package, module, permission) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "postgres" && !is.null(pool)) {
    DBI::dbExecute(pool, "
      DELETE FROM protegr2.group_permissions
      WHERE group_name = $1 AND package = $2 AND module = $3 AND permission = $4
    ", list(group_name, package, module, permission))
    return(invisible(TRUE))
  }

  df <- .permissions_read_gp(config_global, pool)
  df <- df[!(df$group_name == group_name &
             df$package    == package &
             df$module     == module &
             df$permission == permission), , drop = FALSE]
  .permissions_write_gp(config_global, pool, .permissions_norm_gp(df))

  invisible(TRUE)
}


#' Lister tous les accords de tous les groupes
#'
#' Utile pour l'UI admin (étape 8) : afficher l'état complet de la table.
#'
#' @return data.frame : colonnes `group_name`, `package`, `module`, `permission`.
#' @noRd
gp_list_all <- function(config_global, pool) {
  .permissions_norm_gp(.permissions_read_gp(config_global, pool))
}


# ══════════════════════════════════════════════════════════════════════════════
# FONCTIONS group_members (préfixe gm_)
# ══════════════════════════════════════════════════════════════════════════════


#' Ajouter un utilisateur à un groupe
#'
#' En postgres : `INSERT ... ON CONFLICT DO NOTHING` (déjà membre = rien).
#' En s3 : upsert sur le data.frame.
#'
#' @param config_global,pool Voir [gp_get_group_grants()].
#' @param group_name Nom du groupe.
#' @param user_id Identifiant utilisateur (stable).
#'
#' @return `TRUE` (invisible).
#' @noRd
gm_add_member <- function(config_global, pool, group_name, user_id) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "postgres" && !is.null(pool)) {
    DBI::dbExecute(pool, "
      INSERT INTO protegr2.group_members (group_name, user_id)
      VALUES ($1, $2)
      ON CONFLICT (group_name, user_id) DO NOTHING
    ", list(group_name, as.integer(user_id)))
    return(invisible(TRUE))
  }

  df <- .permissions_read_gm(config_global, pool)
  df <- df[!(df$group_name == group_name & df$user_id == as.integer(user_id)), , drop = FALSE]
  new_row <- data.frame(group_name = group_name, user_id = as.integer(user_id))
  df <- rbind(df, new_row)
  .permissions_write_gm(config_global, pool, .permissions_norm_gm(df))

  invisible(TRUE)
}


#' Retirer un utilisateur d'un groupe
#'
#' @return `TRUE` (invisible). Sans effet si l'utilisateur n'était pas membre.
#' @noRd
gm_remove_member <- function(config_global, pool, group_name, user_id) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "postgres" && !is.null(pool)) {
    DBI::dbExecute(pool, "
      DELETE FROM protegr2.group_members
      WHERE group_name = $1 AND user_id = $2
    ", list(group_name, as.integer(user_id)))
    return(invisible(TRUE))
  }

  df <- .permissions_read_gm(config_global, pool)
  df <- df[!(df$group_name == group_name & df$user_id == as.integer(user_id)), , drop = FALSE]
  .permissions_write_gm(config_global, pool, .permissions_norm_gm(df))

  invisible(TRUE)
}


#' Lister les groupes d'un utilisateur
#'
#' @return character vector des noms de groupes auxquels l'utilisateur appartient.
#' @noRd
gm_get_user_groups <- function(config_global, pool, user_id) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "postgres" && !is.null(pool)) {
    res <- DBI::dbGetQuery(pool, "
      SELECT group_name FROM protegr2.group_members WHERE user_id = $1
    ", list(as.integer(user_id)))
    return(res$group_name)
  }

  df <- .permissions_read_gm(config_global, pool)
  df$group_name[df$user_id == as.integer(user_id)]
}


#' Lister les membres d'un groupe
#'
#' @return integer vector des user_id membres du groupe.
#' @noRd
gm_get_group_members <- function(config_global, pool, group_name) {
  backend <- config_global$protegR2$user_config_backend %||% "none"

  if (backend == "postgres" && !is.null(pool)) {
    res <- DBI::dbGetQuery(pool, "
      SELECT user_id FROM protegr2.group_members WHERE group_name = $1
    ", list(group_name))
    return(res$user_id)
  }

  df <- .permissions_read_gm(config_global, pool)
  df$user_id[df$group_name == group_name]
}