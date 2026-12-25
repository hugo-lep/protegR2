#' Build effective permissions for a personnel member
#'
#' Computes the effective permission set by combining all permission groups
#' assigned to the personnel member (UNION — any TRUE wins), then applies
#' individual overrides from `mbhlcore.user_config`. The result is a nested
#' list structured as `config_user$<package>$<module>$<permission>`.
#'
#' Called once at login by protegR2; the result is kept in session memory as
#' `config_user`. The user role (dev bypass, etc.) is managed separately by
#' protegR2 using its own auth variables — it is not included here.
#'
#' @param con A DBI connection or pool object.
#' @param personnel_id Integer personnel ID from `mbhlcore.personnel`.
#'
#' @return A nested named list:
#'   ```
#'   config_user$mbhlmaintenance$work_orders$can_close  # TRUE or NULL
#'   config_user$mbhlmagasin$inventory$can_view         # TRUE or NULL
#'   ```
#'   Any absent key is implicitly `NULL` (default deny).
#' @importFrom stats setNames
#' @export
#'
#' @examples
#' \dontrun{
#' config_user <- build_user_permissions(con, personnel_id = 3L)
#' has_permission(config_user, "mbhlmaintenance", "work_orders", "can_close")
#' }
build_user_permissions <- function(con, personnel_id) {
    # Permissions issues des groupes (UNION: un seul TRUE suffit)
    group_perms <- DBI::dbGetQuery(
        con,
        glue::glue_sql(
            "SELECT pgi.permission_key,
                    BOOL_OR(pgi.is_granted) AS is_granted
             FROM mbhlcore.personnel_permission_groups ppg
             JOIN mbhlcore.permission_groups pg
               ON ppg.group_id = pg.group_id AND pg.is_active = TRUE
             JOIN mbhlcore.permission_group_items pgi
               ON pg.group_id = pgi.group_id
             WHERE ppg.personnel_id = {personnel_id}
             GROUP BY pgi.permission_key",
            .con = con
        )
    )

    config_user <- list()

    for (i in seq_len(nrow(group_perms))) {
        config_user <- .insert_permission(
            config_user,
            key   = group_perms$permission_key[[i]],
            value = isTRUE(group_perms$is_granted[[i]])
        )
    }

    # Overrides individuels (prennent le dessus sur les groupes)
    protegr2_id <- DBI::dbGetQuery(
        con,
        glue::glue_sql(
            "SELECT protegr2_user_id FROM mbhlcore.personnel
             WHERE personnel_id = {personnel_id}",
            .con = con
        )
    )$protegr2_user_id[[1]]

    if (!is.null(protegr2_id) && !is.na(protegr2_id)) {
        overrides <- s3db::db_get_user_config(
            con,
            user_id = protegr2_id,
            schema  = "mbhlcore"
        )
        for (key in names(overrides)) {
            config_user <- .insert_permission(
                config_user,
                key   = key,
                value = isTRUE(overrides[[key]])
            )
        }
    }

    config_user
}


#' Check if a user has a specific permission
#'
#' Returns `TRUE` if the permission is granted, `FALSE` otherwise (including
#' if the key is absent — default deny). In protegR2, this function is extended
#' with a dev role bypass using protegR2's own auth variables.
#'
#' @param config_user Nested list returned by [build_user_permissions()].
#' @param package    Package name, e.g. `"mbhlmaintenance"`.
#' @param module     Module name, e.g. `"work_orders"`.
#' @param permission Permission name, e.g. `"can_close"`.
#'
#' @return `TRUE` or `FALSE`.
#' @export
has_permission <- function(config_user, package, module, permission) {
    isTRUE(config_user[[package]][[module]][[permission]])
}


#' Assert that a user has a specific permission
#'
#' Like [has_permission()], but throws an error if the permission is denied.
#' Use for server-side enforcement of critical actions.
#'
#' @param config_user Nested list returned by [build_user_permissions()].
#' @param package    Package name, e.g. `"mbhlmaintenance"`.
#' @param module     Module name, e.g. `"work_orders"`.
#' @param permission Permission name, e.g. `"can_close"`.
#' @param call The call environment for error reporting. Default: caller env.
#'
#' @return Invisibly returns `TRUE` if permission is granted.
#' @export
assert_permission <- function(config_user, package, module, permission,
                              call = rlang::caller_env()) {
    if (!has_permission(config_user, package, module, permission)) {
        cli::cli_abort(
            c(
                "Permission refusée: {.val {package}.{module}.{permission}}.",
                "i" = "Contactez votre administrateur si vous croyez que c'est une erreur."
            ),
            call = call
        )
    }
    invisible(TRUE)
}


# Insère une permission (clé plate "package.module.permission") dans la
# structure imbriquée de config_user. Ignore les clés mal formées.
.insert_permission <- function(lst, key, value) {
    parts <- strsplit(key, ".", fixed = TRUE)[[1]]
    if (length(parts) != 3L) return(lst)

    pkg  <- parts[[1]]
    mod  <- parts[[2]]
    perm <- parts[[3]]

    if (is.null(lst[[pkg]]))         lst[[pkg]]        <- list()
    if (is.null(lst[[pkg]][[mod]])) lst[[pkg]][[mod]] <- list()

    lst[[pkg]][[mod]][[perm]] <- value
    lst
}
