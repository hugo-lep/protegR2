# ══════════════════════════════════════════════════════════════════════════════
# model_session.R
# ══════════════════════════════════════════════════════════════════════════════
#
# Accès au stockage des sessions (model) : écriture, lecture, suppression.
# Les helpers de format du cookie ({userID}__{token}) sont dans helpers_cookie.R.
#
# Chaque fonction branch selon `user_config_backend` dans config_global :
#   "none" / "s3" → fichiers session/{userID}__{token}.rds sur S3
#   "postgres"    → table protegr2.sessions dans la DB du projet
#
# Le pool postgres est accessible via session$userData$pool (stocké dans
# protegR2_server() au démarrage, NULL si backend != "postgres").
# ══════════════════════════════════════════════════════════════════════════════


#' Enregistrer la session côté serveur et poser le cookie navigateur
#'
#' @param input input de la session shiny
#' @param session Paramètre de session shiny
#'
#' @importFrom tibble tibble
#' @importFrom s3db s3saveRDS_HL
#' @importFrom cookies set_cookie
#' @importFrom DBI dbExecute
#' @importFrom rlang %||%
#'
#' @noRd
cookie_set_user <- function(input, session) {

  finger_print         <- get_fingerprint(input)
  token_value          <- session$userData$user_info$token_value
  session_timeout_mins <- session$userData$user_info$valid_user()$inactivity_delay
  username             <- session$userData$user_info$valid_user()$username
  user_id              <- session$userData$user_info$valid_user()$userID
  cookie_name          <- session$userData$config_global$protegR2$cookie_name
  backend              <- session$userData$config_global$protegR2$user_config_backend %||% "none"
  pool                 <- session$userData$pool
  expiration           <- Sys.time() + (session_timeout_mins * 60)

  if (backend == "postgres" && !is.null(pool)) {

    # ── Enregistrement dans protegr2.sessions ──────────────────────────────
    # ON CONFLICT DO UPDATE : gère les deux cas sans distinction :
    #   - Nouveau login  → INSERT (token inexistant)
    #   - Refresh activité → UPDATE expiration (même token, nouvelle durée)
    DBI::dbExecute(pool,
      "INSERT INTO protegr2.sessions (token_value, username, expiration, finger_print)
       VALUES ($1, $2, $3, $4)
       ON CONFLICT (token_value) DO UPDATE
       SET expiration   = EXCLUDED.expiration,
           finger_print = EXCLUDED.finger_print",
      list(token_value, username, expiration, finger_print$fingerprint)
    )
    message("Session enregistrée dans protegr2.sessions (postgres)")

  } else if (backend == "local") {

    # ── Enregistrement en mémoire ──────────────────────────────────────────
    # .local_sessions est un environnement au niveau du package (protegR2_local.R).
    # Partagé entre toutes les sessions Shiny du même process R.
    # Perdu au restart — comportement intentionnel du mode local.
    .local_sessions[[token_value]] <- list(
      username     = username,
      expiration   = expiration,
      finger_print = finger_print$fingerprint
    )
    message("Session locale enregistrée en mémoire pour : ", username)

  } else {

    # ── Enregistrement sur S3 ──────────────────────────────────────────────
    # Fichier de session : userID, token, expiration, fingerprint, username.
    # Le hash du mot de passe n'est JAMAIS stocké ici.
    # Nom du fichier : session/{userID}__{token}.rds — l'userID dans le nom
    # permet l'invalidation ciblée par préfixe (voir cookie_validator_delete).
    data_to_save_S3 <- tibble(
      userID       = user_id,
      token_value  = token_value,
      expiration   = expiration,
      finger_print = finger_print$fingerprint,
      username     = username
    )
    s3saveRDS_HL(
      value       = data_to_save_S3,
      object_name = paste0("session/", user_id, "__", token_value, ".rds")
    )
    message("Fichier de session sauvegardé sur S3")
  }

  # ── Cookie navigateur ──────────────────────────────────────────────────────
  # Toujours posé peu importe le backend.
  # Contient "{userID}__{token}" (voir make_cookie_value). L'userID localise le
  # fichier S3 ; le token reste le secret. Expiration alignée sur la session.
  # Ex : 30 min → 30 / 1440 ≈ 0.021 jour.
  set_cookie(
    cookie_name  = cookie_name,
    cookie_value = make_cookie_value(user_id, token_value),
    expiration   = session_timeout_mins / (60 * 24)
  )
  message("Cookie navigateur enregistré")
}


#' Supprimer le cookie navigateur à la déconnexion
#'
#' @param session Paramètre de session shiny
#'
#' @importFrom cookies remove_cookie
#'
#' @noRd
cookie_remove_user <- function(session) {
  remove_cookie(session$userData$config_global$protegR2$cookie_name)
  message("Cookie navigateur supprimé")
}


# Ancienne fonction de refresh de cookie par activité — remplacée par le bloc
# throttled_inputs dans protegR2_server() (Phase 2.3). Conservée ici pour
# référence mais n'est plus appelée. Non exportée.
#
#' @importFrom shiny observeEvent reactiveValuesToList req
#' @importFrom s3db s3exist_HL
#' @noRd
cookie_activity_timestamp <- function(just_logged_out, input, session) {

  observeEvent(reactiveValuesToList(input), {
    req(session$userData$user_info$token_value)
    req(session$userData$user_info$user_auth())
    req(session$userData$config_s3_location$s3_main_folder)

    now <- Sys.time()
    session$userData$timestamp_activity(now)
    # Chemin S3 avec userID (session/{userID}__{token}.rds, correction 0.2).
    # NB : fonction non appelée, mise en cohérence pour éviter un piège si réactivée.
    user_id       <- session$userData$user_info$valid_user()$userID
    session_token <- session$userData$user_info$token_value
    file_path <- paste0("session/", user_id, "__", session_token, ".rds")

    if (!s3exist_HL(object = file_path)) {
      just_logged_out(TRUE)
      session$userData$user_info$user_auth(NULL)
      session$userData$user_info$auth_status("out")   # P4 (fonction non appelée, cohérence)
    }

    if (as.numeric(difftime(now, session$userData$timestamp_cookie(), units = "secs")) >
        session$userData$config_global$protegR2$security$cookie_throttle_ms / 1000) {
      cookie_set_user(input, session)
      session$userData$timestamp_cookie(now)
    }
  })
}


utils::globalVariables(c("finger_print"))

#' Reconnexion automatique via cookie si la session est encore valide
#'
#' @description
#' Lit le cookie du navigateur, vérifie la session côté serveur (S3 ou postgres)
#' et retourne les données de session si valides, NULL sinon.
#'
#' @param input variable input de la session shiny
#' @param session variable session de la session shiny
#'
#' @importFrom cookies get_cookie
#' @importFrom s3db s3exist_HL s3readRDS_HL
#' @importFrom DBI dbGetQuery
#' @importFrom rlang %||%
#'
#' @noRd
cookie_auto_login <- function(input, session) {

  cookie_raw <- cookies::get_cookie(session$userData$config_global$protegR2$cookie_name)

  # Pas de cookie → rien à faire
  if (is.null(cookie_raw)) return(NULL)

  # Décomposition "{userID}__{token}". NULL si cookie à l'ancien format
  # (token seul) ou malformé → on abandonne l'auto-login → re-login manuel.
  parsed <- parse_cookie_value(cookie_raw)
  if (is.null(parsed)) return(NULL)
  cookie_user_id <- parsed$user_id
  cookie_token   <- parsed$token

  finger_print_var <- get_fingerprint(input)
  backend          <- session$userData$config_global$protegR2$user_config_backend %||% "none"
  pool             <- session$userData$pool

  if (backend == "postgres" && !is.null(pool)) {

    # ── Vérification dans protegr2.sessions ───────────────────────────────
    # La requête vérifie en une seule fois : token, fingerprint, et expiration.
    # Si une seule ligne retournée → session valide.
    result <- tryCatch(
      DBI::dbGetQuery(pool,
        "SELECT token_value, username, expiration, finger_print
         FROM protegr2.sessions
         WHERE token_value  = $1
           AND finger_print = $2
           AND expiration   > NOW()",
        list(cookie_token, finger_print_var$fingerprint)
      ),
      error = function(e) {
        message("Erreur lecture session postgres : ", e$message)
        return(NULL)
      }
    )
    if (!is.null(result) && nrow(result) == 1) return(result)

  } else if (backend == "local") {

    # ── Vérification en mémoire ────────────────────────────────────────────
    # Vérifie token, fingerprint et expiration dans .local_sessions.
    # Retourne un data.frame d'une ligne (même structure que postgres/S3)
    # pour que le code appelant soit identique quel que soit le backend.
    s <- .local_sessions[[cookie_token]]
    if (!is.null(s) &&
        s$finger_print == finger_print_var$fingerprint &&
        s$expiration   > Sys.time()) {
      return(data.frame(
        token_value  = cookie_token,
        username     = s$username,
        expiration   = s$expiration,
        finger_print = s$finger_print,
        stringsAsFactors = FALSE
      ))
    }

  } else {

    # ── Vérification sur S3 ────────────────────────────────────────────────
    #
    # Deux niveaux de sévérité distincts pour les logs :
    #
    #   Cas normaux (pas de fichier, session expirée, fingerprint mismatch)
    #   → retour NULL silencieux, pas de log. C'est le comportement attendu
    #     quand l'utilisateur n'a pas de session active.
    #
    #   Erreurs infrastructure (S3 inaccessible, credentials invalides, réseau)
    #   → warning() visible dans les logs serveur. Le comportement utilisateur
    #     est identique (retour à la page de login), mais l'erreur est traçable.
    #     warning() survivra à la migration vers logger::log_warn() en Phase 4.5.
    #
    # s3exist_HL est protégé par un tryCatch : sans ça, une erreur réseau ici
    # remontait jusqu'à l'observer Shiny et pouvait crasher la session.

    # Chemin reconstruit depuis l'userID + le token du cookie.
    file_path <- paste0("session/", cookie_user_id, "__", cookie_token, ".rds")

    # ── Étape 1 : vérifier l'existence du fichier de session ────────────────
    file_exists <- tryCatch(
      s3exist_HL(object = file_path),
      error = function(e) {
        warning("[protegR2] Auto-login — S3 inaccessible (s3exist_HL) : ", e$message)
        NA  # NA = erreur infrastructure, distinct de FALSE = fichier absent
      }
    )

    # Erreur réseau ou credentials → retour NULL sans tenter de lire
    if (is.na(file_exists)) return(NULL)

    # Fichier absent → session expirée ou jamais créée, cas normal
    if (!file_exists) return(NULL)

    # ── Étape 2 : lire et valider le fichier de session ──────────────────────
    S3_save_cookie <- tryCatch(
      s3readRDS_HL(file_path),
      error = function(e) {
        warning("[protegR2] Auto-login — lecture session S3 échouée : ", e$message)
        NULL
      }
    )

    # Lecture échouée (fichier corrompu, accès refusé) → déjà loggué ci-dessus
    if (is.null(S3_save_cookie)) return(NULL)

    # Validation fingerprint + expiration — cas normaux, pas de log
    S3_save_cookie_valid <- S3_save_cookie %>%
      filter(finger_print == finger_print_var$fingerprint,
             expiration > Sys.time())

    if (nrow(S3_save_cookie_valid) == 1) return(S3_save_cookie_valid)
  }

  return(NULL)
}


utils::globalVariables(c("fichier"))

#' Supprimer les tokens de session d'un ou plusieurs utilisateurs
#'
#' @description
#' Appelé au login pour invalider les sessions précédentes du même utilisateur
#' (mécanisme de détection de session simultanée — Option B).
#'
#' @param users Vecteur de noms d'utilisateurs dont on veut supprimer les sessions
#' @param session variable de la session shiny
#' @param except Token de session à NE PAS supprimer (défaut NULL). Sert au login :
#'   on crée le nouveau token AVANT d'invalider les anciens, puis on appelle cette
#'   fonction avec `except = nouveau_token` pour épargner la session fraîchement
#'   créée. Évite la fenêtre où l'utilisateur n'a aucune session valide (race
#'   condition au login concurrent). Quand NULL, toutes les sessions des `users`
#'   sont supprimées (cas admin : déconnecter un autre utilisateur).
#' @param user_ids Vecteur d'userID correspondant aux `users` (défaut NULL).
#'   Utilisé UNIQUEMENT par le backend S3 : les fichiers étant nommés
#'   session/{userID}__{token}.rds, on supprime via s3list(prefix=
#'   "session/{userID}__") — sans lire le contenu d'aucun fichier (O(k) au lieu
#'   du scan O(n) qui lisait toutes les sessions). postgres/local ignorent ce
#'   paramètre (ils indexent déjà par username/token). Si NULL côté S3, on
#'   retombe sur l'ancien scan complet (chemin défensif, normalement non emprunté).
#'
#' @importFrom purrr map_dfr walk
#' @importFrom dplyr pull bind_rows filter mutate
#' @importFrom s3db s3list_HL s3delete_HL s3readRDS_HL
#' @importFrom DBI dbExecute
#' @importFrom rlang %||%
#'
#' @noRd
cookie_validator_delete <- function(users, session, except = NULL, user_ids = NULL) {

  backend <- session$userData$config_global$protegR2$user_config_backend %||% "none"
  pool    <- session$userData$pool

  if (backend == "postgres" && !is.null(pool)) {

    # ── Suppression dans protegr2.sessions ────────────────────────────────
    # Un DELETE par utilisateur — simple et lisible.
    # `except` : on ajoute `AND token_value <> $2` pour épargner le token courant.
    # SQL construit conditionnellement (plutôt qu'un `token_value <> $2` avec $2
    # potentiellement NULL) car en SQL `token_value <> NULL` vaut NULL → la ligne
    # ne serait JAMAIS supprimée. On évite ce piège avec deux requêtes distinctes.
    for (u in users) {
      if (is.null(except)) {
        DBI::dbExecute(pool,
          "DELETE FROM protegr2.sessions WHERE username = $1",
          list(u)
        )
      } else {
        DBI::dbExecute(pool,
          "DELETE FROM protegr2.sessions WHERE username = $1 AND token_value <> $2",
          list(u, except)
        )
      }
    }
    message("Session(s) supprimées dans postgres pour : ", paste(users, collapse = ", "))

  } else if (backend == "local") {

    # ── Suppression en mémoire ─────────────────────────────────────────────
    # Parcourt .local_sessions et supprime les tokens appartenant aux users.
    # `next` sur `except` : la clé de l'env EST le token, donc on saute
    # directement la session à épargner.
    all_tokens <- ls(.local_sessions)
    for (tok in all_tokens) {
      if (!is.null(except) && identical(tok, except)) next
      if (.local_sessions[[tok]]$username %in% users) {
        rm(list = tok, envir = .local_sessions)
      }
    }
    message("Session(s) locales supprimées pour : ", paste(users, collapse = ", "))

  } else if (!is.null(user_ids)) {

    # ── Suppression sur S3 — chemin ciblé par userID (le cas normal) ───────
    # C'est la correction 0.2 : au lieu de lister TOUTES les sessions et de lire
    # le contenu de chaque fichier pour trouver celles du user (scan O(n)), on
    # liste directement par préfixe session/{userID}__ → seules les clés de cet
    # utilisateur reviennent, SANS lecture de contenu. La clé S3 elle-même
    # (renvoyée par s3list) est passée à s3delete_HL — pas de reconstruction de
    # chemin, donc robuste à un éventuel préfixe main folder.
    for (uid in user_ids) {
      objets <- s3list_HL(prefix = paste0("session/", uid, "__"))
      keys   <- vapply(objets, function(x) x[["Key"]], character(1))

      # `except` : épargner le token courant (session/{uid}__{except}.rds).
      # endsWith sur "__{except}.rds" : insensible à un préfixe main folder, et
      # le token étant un UUID unique, le suffixe identifie le fichier sans
      # ambiguïté. Indispensable depuis l'inversion d'ordre au login (0.4) :
      # perform_login a déjà écrit la nouvelle session avant cet appel.
      if (!is.null(except) && length(keys) > 0) {
        keys <- keys[!endsWith(keys, paste0("__", except, ".rds"))]
      }

      if (length(keys) > 0) keys %>% walk(s3delete_HL, main_folder = FALSE)
    }
    message("Session(s) S3 supprimées pour userID : ", paste(user_ids, collapse = ", "))

  } else {

    # ── Suppression sur S3 — chemin défensif sans userID (scan O(n)) ───────
    # Atteint seulement si un appelant n'a pas fourni user_ids. Conserve
    # l'ancien comportement (lecture de chaque fichier) pour ne jamais laisser
    # des sessions non invalidées — au prix de la performance.
    objets   <- s3list_HL(prefix = "session/")
    fichiers <- sapply(objets, function(x) x[["Key"]])

    if (length(fichiers) > 0) {
      files_to_delete <- fichiers %>%
        map_dfr(~ s3readRDS_HL(.x, main_folder = FALSE) %>%
                  mutate(fichier = .x)) %>%
        bind_rows() %>%
        filter(username %in% users) %>%
        pull(fichier)

      if (!is.null(except)) {
        files_to_delete <- files_to_delete[!endsWith(files_to_delete, paste0("__", except, ".rds"))]
      }

      files_to_delete %>% walk(s3delete_HL, main_folder = FALSE)
      message("Cookie validator(s) S3 supprimé(s) — scan complet")
    }
  }
}


#' La session courante est-elle encore valide (présente ET non expirée) ?
#'
#' @description
#' Interroge le stockage de session pour le token courant et vérifie qu'il
#' existe ET n'est pas expiré. Utilisé par le refresh d'activité
#' (server_session_checks) : si invalide, on déconnecte ; sinon on prolonge.
#'
#' Le branchement backend est extrait ici (plutôt que dans l'observer) pour être
#' unit-testable sans `testServer` (throttle/invalidateLater rendent l'observer
#' pénible à tester). Toutes les entrées viennent de `session` (config_global,
#' pool, token, userID déjà stockés dans session$userData au démarrage).
#'
#' @param session Session Shiny.
#' @param now Instant de référence pour la comparaison d'expiration (défaut
#'   \code{Sys.time()}) — paramétrable pour des tests déterministes.
#'
#' @return TRUE si la session est présente et non expirée, FALSE sinon.
#'
#' @importFrom DBI dbGetQuery
#' @importFrom s3db s3exist_HL s3readRDS_HL
#' @importFrom dplyr pull
#' @importFrom magrittr %>%
#' @importFrom rlang %||%
#'
#' @noRd
session_is_valid <- function(session, now = Sys.time()) {

  backend     <- session$userData$config_global$protegR2$user_config_backend %||% "none"
  pool        <- session$userData$pool
  token_value <- session$userData$user_info$token_value

  if (backend == "postgres" && !is.null(pool)) {
    # Une ligne exactement ET expiration future.
    result <- DBI::dbGetQuery(pool,
      "SELECT expiration FROM protegr2.sessions WHERE token_value = $1",
      list(token_value)
    )
    nrow(result) == 1 && result$expiration[1] > now

  } else if (backend == "local") {
    # Vérification en mémoire — aucun appel réseau.
    exists(token_value, envir = .local_sessions) &&
      .local_sessions[[token_value]]$expiration > now

  } else {
    # S3 : chemin session/{userID}__{token}.rds — présence + expiration (>= now).
    user_id   <- session$userData$user_info$valid_user()$userID
    file_path <- paste0("session/", user_id, "__", token_value, ".rds")
    s3exist_HL(object = file_path) &&
      s3readRDS_HL(object = file_path) %>% pull(expiration) >= now
  }
}


#' Le token de session courant existe-t-il encore côté serveur ?
#'
#' @description
#' Vérifie la SEULE présence du token (mécanisme Option B : détecter qu'un autre
#' login a supprimé ce token). Utilisé par la vérification périodique 45s
#' (server_session_checks). Distinct de \code{session_is_valid()} : côté postgres
#' on ne vérifie ici QUE l'existence (COUNT), pas l'expiration — comportement
#' historique volontaire (l'expiration postgres est gérée par le refresh). Local
#' vérifie aussi l'expiration (comme à l'origine) ; S3 vérifie la seule présence.
#'
#' @param session Session Shiny.
#'
#' @return TRUE si le token existe encore, FALSE sinon.
#'
#' @importFrom DBI dbGetQuery
#' @importFrom s3db s3exist_HL
#' @importFrom rlang %||%
#'
#' @noRd
session_token_exists <- function(session) {

  backend     <- session$userData$config_global$protegR2$user_config_backend %||% "none"
  pool        <- session$userData$pool
  token_value <- session$userData$user_info$token_value

  if (backend == "postgres" && !is.null(pool)) {
    # Présence seule (COUNT) — pas de filtre d'expiration (comportement historique).
    result <- DBI::dbGetQuery(pool,
      "SELECT COUNT(*) AS n FROM protegr2.sessions WHERE token_value = $1",
      list(token_value)
    )
    result$n > 0

  } else if (backend == "local") {
    # En mémoire — présent et non expiré.
    exists(token_value, envir = .local_sessions) &&
      .local_sessions[[token_value]]$expiration > Sys.time()

  } else {
    # S3 : simple existence du fichier session/{userID}__{token}.rds.
    user_id   <- session$userData$user_info$valid_user()$userID
    file_path <- paste0("session/", user_id, "__", token_value, ".rds")
    s3exist_HL(object = file_path)
  }
}
