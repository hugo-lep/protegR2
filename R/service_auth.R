# ══════════════════════════════════════════════════════════════════════════════
# service_auth.R
# ══════════════════════════════════════════════════════════════════════════════
#
# Logique métier de l'authentification : orchestration login/logout
# (perform_login / perform_logout) + gardes du flux de login
# (increment_failures, check_host_access, extraites de protegR2_server en D.2).
# ══════════════════════════════════════════════════════════════════════════════


#' Incrémente le compteur d'échecs de connexion (protection brute force)
#'
#' Extraite de protegR2_server() (Phase D.2) : `config_global` est passé
#' explicitement au lieu d'être capturé par closure via `session`.
#'
#' Règle : sous `max_login_attempts` → compteur incrémenté sans verrou ; au-delà
#' → verrou de `lockout_duration_s` secondes. Seuils lus dans
#' `config_global$protegR2$security` (fallback `%||%` si absent). Verrou local à
#' la session (disparaît si l'onglet est fermé — verrou persistant S3 prévu 2.7).
#'
#' @param failures Liste courante `list(count, locked_until)`.
#' @param config_global Configuration globale (seuils de sécurité).
#' @return `list(count, locked_until)` mise à jour.
#'
#' @importFrom rlang %||%
#' @noRd
increment_failures <- function(failures, config_global) {
  security     <- config_global$protegR2$security
  max_attempts <- security$max_login_attempts %||% 5
  lockout_s    <- security$lockout_duration_s %||% 30

  new_count    <- failures$count + 1
  locked_until <- if (new_count >= max_attempts) Sys.time() + lockout_s else NULL
  list(count = new_count, locked_until = locked_until)
}


#' Vérifie l'accès à un host restreint (dev_access)
#'
#' Extraite de protegR2_server() (Phase D.2), dépendances explicites.
#'
#' Certains hosts (staging/dev) exigent `dev_access = TRUE`. Le rôle "dev" passe
#' toujours. Liste des hosts dans `config_global$protegR2$security$restricted_hosts`
#' (NULL/vide → accès libre). `override_host` permet de simuler un host en local.
#'
#' @param valid_user Infos utilisateur (`role`, `dev_access`).
#' @param config_global Configuration globale (`restricted_hosts`, `override_host`).
#' @param session Session Shiny (`clientData` + `sendSweetAlert`).
#' @param tr Fonction de traduction.
#' @return `TRUE` si accès accordé ; `FALSE` (+ alerte) si refusé.
#'
#' @importFrom shinyWidgets sendSweetAlert
#' @importFrom rlang %||%
#' @noRd
check_host_access <- function(valid_user, config_global, session, tr) {

  restricted <- config_global$protegR2$security$restricted_hosts

  # Aucun host restreint configuré → accès libre pour tous
  if (is.null(restricted) || length(restricted) == 0) return(TRUE)

  # Identifiant de l'URL courante : hostname + pathname (supporte sous-domaine
  # et sous-dossier). override_host permet de simuler n'importe quelle valeur en local.
  current_host <- config_global$protegR2$security$override_host %||%
                  paste0(session$clientData$url_hostname,
                         session$clientData$url_pathname)

  # URL non restreinte → accès libre
  if (!current_host %in% restricted) return(TRUE)

  # Host restreint : "dev" passe toujours ; les autres ont besoin du flag.
  # isTRUE() gère dev_access absent/NA (utilisateurs créés avant la colonne).
  if (valid_user$role == "dev" || isTRUE(valid_user$dev_access)) return(TRUE)

  # Accès refusé — message clair et arrêt.
  sendSweetAlert(
    session,
    title = tr("access_denied")       %||% "Accès refusé",
    text  = tr("dev_access_required") %||%
            paste0("Votre compte n'est pas autorisé à accéder",
                   " à cette version de l'application."),
    type  = "error"
  )
  FALSE
}


#' Fonction pour se connecter
#'
#' @param valid_user Liste de liste avec les infos de l'utilisateur qui se connecte
#' @param token_value Token de la session à débuter
#' @param input input de la session shiny
#' @param session variable de la session shiny
#'
#' @importFrom stringr str_c
#'
#' @noRd
perform_login <- function(valid_user, token_value, input, session) {

  # Mise à jour des informations de session dans userData
  session$userData$user_info$token_value <- token_value
  session$userData$user_info$valid_user(valid_user)
  session$userData$user_info$user_role(valid_user$role)

  message(str_c("Utilisateur connecté : ", valid_user$username, " | rôle : ", valid_user$role))

  # Enregistrement de la session côté serveur (S3 ou postgres) + cookie navigateur
  cookie_set_user(input = input, session = session)
}

utils::globalVariables(c(
  "Key", "config_s3_location", "expiration", "sessions", "user", "token", "shiny_token"
))

#' Action lors du logout
#'
#' @description
#' Supprime le token de session côté serveur, déconnecte les sessions concurrentes,
#' supprime le cookie navigateur et réinitialise l'état de la session Shiny.
#'
#' @param session Variable de la session shiny
#'
#' @importFrom s3db s3list_HL s3readRDS_HL s3delete_HL
#' @importFrom dplyr pull filter bind_rows mutate
#' @importFrom purrr map map_chr map_dfr walk
#' @importFrom stringr str_c
#' @importFrom magrittr %>%
#' @importFrom DBI dbExecute
#' @importFrom rlang %||%
#'
#' @noRd
perform_logout <- function(session) {

  token_value      <- session$userData$user_info$token_value
  current_username <- session$user
  backend          <- session$userData$config_global$protegR2$user_config_backend %||% "none"
  pool             <- session$userData$pool

  # ── Suppression du token côté serveur ────────────────────────────────────────
  #
  # Les deux backends suppriment le token courant ET nettoient les tokens expirés
  # en une seule opération pour éviter l'accumulation d'entrées orphelines.

  if (backend == "postgres" && !is.null(pool)) {

    DBI::dbExecute(pool,
      "DELETE FROM protegr2.sessions
       WHERE token_value = $1 OR expiration < NOW()",
      list(token_value)
    )
    message("Token supprimé de protegr2.sessions (postgres)")

  } else if (backend == "local") {

    # ── Suppression en mémoire ────────────────────────────────────────────
    # Supprime le token courant + nettoie les tokens expirés (évite l'accumulation).
    all_tokens <- ls(.local_sessions)
    now        <- Sys.time()
    for (tok in all_tokens) {
      if (tok == token_value || .local_sessions[[tok]]$expiration < now) {
        rm(list = tok, envir = .local_sessions)
      }
    }
    message("Token local supprimé")

  } else {

    # Liste toutes les sessions S3 puis lit leur contenu — nécessaire car
    # l'expiration n'est connue qu'en lisant le fichier (nettoyage des sessions
    # expirées, toutes confondues = portée 0.3, coût O(n) inchangé).
    #
    # On supprime par la CLÉ RÉELLE renvoyée par s3list (champ .key), jamais par
    # un chemin reconstruit depuis le token : les fichiers sont désormais nommés
    # session/{userID}__{token}.rds (correction 0.2), et la clé réelle gère aussi
    # un éventuel préfixe main folder. On identifie par le CONTENU (token_value,
    # expiration), donc le format du nom de fichier n'a aucune importance ici.
    objets <- s3list_HL(prefix = "session/")
    keys   <- vapply(objets, function(x) x[["Key"]], character(1))

    keys_a_supprimer <- if (length(keys) > 0) {
      infos <- keys %>%
        map_dfr(~ s3readRDS_HL(.x, main_folder = FALSE) %>% mutate(.key = .x))
      # Session courante (par token) + toutes les sessions expirées.
      cle_courante  <- infos$.key[infos$token_value == token_value]
      cles_expirees <- infos$.key[infos$expiration < Sys.time()]
      unique(c(cle_courante, cles_expirees))
    } else {
      character(0)
    }

    if (length(keys_a_supprimer) > 0) {
      keys_a_supprimer %>% walk(s3delete_HL, main_folder = FALSE)
    }
    message("Token(s) S3 supprimé(s)")
  }

  # ── Déconnexion des sessions Shiny concurrentes du même utilisateur ──────────
  #
  # L'environnement in-memory `sessions` recense toutes les sessions Shiny actives.
  # On envoie forceDisconnect aux autres sessions du même utilisateur
  # (autre onglet, autre appareil). Identique pour S3 et postgres.
  active_shiny_session <- lapply(ls(sessions), function(tok) {
    s <- sessions[[tok]]$session
    list(token = tok, user = s$user)
  }) %>%
    purrr::map_dfr(~tibble(user = .x$user, shiny_token = .x$token))

  shiny_session_to_remove <- active_shiny_session %>%
    filter(user == current_username, shiny_token != session$token) %>%
    pull(shiny_token)

  for (tok in shiny_session_to_remove) {
    s <- sessions[[tok]]$session
    if (!is.null(s)) {
      s$sendCustomMessage("forceDisconnect", list(
        message = "Votre session a été fermée suite à une déconnexion sur un autre appareil ou navigateur."
      ))
    }
    rm(list = tok, envir = sessions)
  }

  # ── Nettoyage cookie + état session ──────────────────────────────────────────
  cookie_remove_user(session)
  session$user <- NULL
  session$userData$user_info$valid_user(NULL)
  session$userData$user_info$user_auth(NULL)
  session$userData$user_info$auth_status("out")   # P4 : rend la page de login
  message("Utilisateur déconnecté.")
}
