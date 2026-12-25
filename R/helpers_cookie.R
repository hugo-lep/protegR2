# ══════════════════════════════════════════════════════════════════════════════
# helpers_cookie.R
# ══════════════════════════════════════════════════════════════════════════════
#
# Helpers PURS de format du cookie de session : (dé)composition de la valeur
# "{userID}__{token}". Aucun accès données, aucune session Shiny.
# Le stockage des sessions (lecture/écriture/suppression) est dans model_session.R.

# ══════════════════════════════════════════════════════════════════════════════
# Format du cookie : "{userID}__{token}"
# ══════════════════════════════════════════════════════════════════════════════
#
# Le cookie encode l'userID ET le token, séparés par "__".
#
# Pourquoi l'userID dans le cookie ?
#   Sur S3, le fichier de session est nommé session/{userID}__{token}.rds. Cela
#   permet d'invalider les sessions d'un utilisateur via s3list(prefix=
#   "session/{userID}__") — sans lire le contenu de chaque fichier (scan O(n)
#   évité au login/logout). Mais au refresh (auto-login), on ne dispose que du
#   cookie : il doit donc porter l'userID pour reconstruire le chemin du fichier.
#
# ⚠️ SÉCURITÉ — l'userID est un LOCALISATEUR, jamais une AUTORITÉ.
#   Le cookie est modifiable côté client. L'userID ne sert qu'à TROUVER le
#   fichier de session ; le rôle et l'identité viennent toujours du fichier
#   côté serveur (et de users_auth.rds), jamais du cookie. Un userID falsifié
#   ne fait que pointer vers un fichier inexistant → échec. Le token (UUID,
#   122 bits, sans "__") reste le seul secret d'authentification.
#
# Pourquoi userID et non username ? L'userID est immuable (un renommage
# d'utilisateur n'orpheline pas ses sessions) et sans caractères problématiques
# pour une clé S3 ou pour le délimiteur "__".

#' Construit la valeur du cookie à partir de l'userID et du token
#' @noRd
make_cookie_value <- function(user_id, token) {
  paste0(user_id, "__", token)
}

#' Décompose la valeur du cookie en userID + token
#'
#' Retourne NULL si le cookie est absent, vide, ou à l'ancien format (token
#' seul, sans "__") — ce dernier cas force un re-login propre (migration
#' gracieuse vers le nouveau format). Le token étant un UUID sans "__", le
#' split sur "__" donne toujours exactement 2 parties pour un cookie valide.
#'
#' @noRd
parse_cookie_value <- function(raw) {
  if (is.null(raw) || !nzchar(raw)) return(NULL)
  parts <- strsplit(raw, "__", fixed = TRUE)[[1]]
  if (length(parts) != 2L) return(NULL)
  list(user_id = parts[[1]], token = parts[[2]])
}
