# Architecture de protegR2 — carte du package

> **But de ce document (Phase B du chantier ménage)** : cartographier le package
> AVANT de déplacer/renommer quoi que ce soit. Sert de référence pendant les
> phases C (réorg fichiers), D (split `protegR2.R`), E (split `mod_config`) et
> F (audit des exports). Voir le plan de match dans la mémoire du projet.
>
> Documents liés : [`auth_flow.md`](auth_flow.md), [`session_management.md`](session_management.md),
> [`layout_architecture.md`](layout_architecture.md).
>
> _Généré le 2026-06-25 par scan de `R/` + `NAMESPACE`. Mis à jour le 2026-06-27 après la Phase C (réorg taxonomie)._

---

## 1. Vue d'ensemble

`protegR2` est un **vrai package** d'authentification Shiny (bslib). Il est installé
(via renv) dans les projets clients (mbhlcore, pascan, finance…). La frontière
package ↔ projet :

- **Dans le package** : toute la logique d'auth, les modules de config, les
  fonctions d'init, et `protegR2_ui()` / `protegR2_server()` (appelés par le
  `ui.R` / `server.R` du projet — **non copiés**, cf. CLAUDE.md corrigé).
- **Copié dans le projet** (`inst/files_to_copy/`) : `protegR2_login_ui.R`
  (personnalisable), `protegR2_load_modules_UIs/servers.R`, `global.R`, `ui.R`,
  `server.R`, les templates de layout.

18 fichiers R (après réorg Phase C ; avant split D/E), ~70 fonctions, **40 exportées**.

---

## 2. Carte fichier → fonctions

Légende : **🔓 exporté** · 🔒 interne (`@noRd`) · 💀 code mort.
_Structure post-Phase C (réorg taxonomie faite). `protegR2.R` et `mod_config.R` attendent D/E._

### À découper (D / E)
| Fichier (lignes) | Fonctions | Rôle |
|---|---|---|
| **protegR2.R** (1090) ⚠️→D | 🔓 `protegR2_ui`, 🔓 `protegR2_server` (+ helpers imbriqués `increment_failures`, `check_host_access`) | UI + serveur (monolithe) |
| **protegR2_mod_config.R** (655) ⚠️→E | 🔓 `mod_config_ui1..4`, 🔓 `mod_config_server` | Module config (admin/super_admin/dev/self) |

### `model_` — accès aux données
| Fichier | Fonctions | Rôle |
|---|---|---|
| **model_session.R** | 🔒 `cookie_set_user`, `cookie_auto_login`, `cookie_validator_delete`, `cookie_remove_user`, 💀 `cookie_activity_timestamp` | Stockage des sessions (3 backends) |
| **model_users_auth.R** | 🔒 `read_users_auth_cached`, `write_users_auth` ; **env `.users_auth_cache`** | Accès users_auth + cache (P5) |
| **model_user_config.R** | 🔓 `get_user_config`, `set_user_config` | Config utilisateur (4 backends) |

### `service_` — logique métier
| Fichier | Fonctions | Rôle |
|---|---|---|
| **service_auth.R** | 🔒 `perform_login`, `perform_logout` | Orchestration login/logout |
| **service_permissions.R** | 🔓 `build_user_permissions`, `has_permission`, `assert_permission` ; 🔒 `.insert_permission` | Logique permissions |
| **service_fingerprint.R** | 🔒 `get_fingerprint`, `fetch_client_ip` | Fingerprint |

### `helpers_` — utilitaires partagés
| Fichier | Fonctions | Rôle |
|---|---|---|
| **helpers_cookie.R** | 🔒 `make_cookie_value`, `parse_cookie_value` | Format du cookie (pur) |
| **helpers_ui.R** | 🔓 `protegr2_layout_controls`, `protegr2_lang_dropdown`, `protegr2_dropdown_panel` ; 🔒 `protegR2_make_theme`, `protegR2_splash_ui` | Composants & écrans UI |
| **helpers_badge.R** | 🔓 `protegr2_badge_button`, `protegr2_update_badge` ; 🔒 `protegr2_badge_dependency` | Bouton à badge animé + sa dépendance HTML |

### Conservés tels quels
| Fichier (lignes) | Fonctions | Rôle |
|---|---|---|
| **protegR2_mod_demo.R** (464) | 🔓 15 modules `mod_demo*`, `mod_fillable*`, `mod_user_config*` | Modules de démo / exemples (cf. §5) |
| **protegR2_init.R** (353) | 🔓 `protegR2_init`, `protegR2_init_project`, `protegR2_init_layout`, `protegR2_init_users`, `protegR2_init_postgres`, `protegR2_setup`, `protegR2_init_config_global` ; 🔒 `update_config_global_s3` | Initialisation / setup |
| **protegR2_local.R** (247) | 🔓 `protegR2_build_local_users`, `protegR2_local_config` ; 🔒 `protegR2_local_users_default`, `.local_config_user_default` ; **env `.local_sessions`** | Backend local (test/démo) |
| **protegR2_startup_check.R** (223) | 🔓 `protegR2_startup_check` (+ `.ok` imbriqué) | Validation au démarrage |
| **protegR2_mod_config_fcts.R** (42) | 🔒 `protegR2_fct_validate_password`, `protegR2_fct_change_pwd` | Helpers du module config (→ E) |
| **project_fn.R** (87) | 🔒 `project_fn`, `project_var` | Pont package ↔ projet |
| **theme_avn.R** (83) | 🔓 `theme_avn` | Thème bslib |

`make_tr` (i18n) est **importé de `utilsHL`**, pas défini ici.

---

## 3. Le monolithe `protegR2.R` (cible du split D)

`protegR2_ui()` (l. 41-253) et `protegR2_server()` (l. 254-1090). Le serveur
contient deux helpers **imbriqués** (à extraire) et une série de blocs réactifs.
Unités de découpage proposées :

| Bloc dans `protegR2_server()` | → helper proposé |
|---|---|
| Init (config, reactiveVals, captures `project_fn`, `add_cookie_handlers`) | `server_init()` ou reste dans le shell |
| `increment_failures()` (l. 272), `check_host_access()` (l. 297) imbriqués | → fonctions de package testables |
| `observeEvent(input$login)` — login manuel | `server_login()` |
| `observe()` — auto-login cookie | `server_auto_login()` |
| `observeEvent(input$logout)` | `server_logout()` |
| `renderUI(output$main_ui)` — splash/login/app (`auth_status`) | `server_render_main()` |
| `observeEvent(input$nav_tab)` — sauvegarde URL | `server_url_restore()` |
| `observe` thème + `observeEvent(dark_mode_toggle)` | `server_theme()` |
| `observe` throttle activité (refresh cookie + validité) | `server_session_checks()` |
| `observe` vérif token 45s | (idem `server_session_checks()`) |

**Règle (du plan)** : chaque helper prend ses dépendances en argument (session,
config_global, reactiveVals, fonctions `project_fn`, `tr`) — **pas de capture
implicite par closure**.

---

## 4. Graphe de dépendances (chaînes clés)

```
protegR2_server()
 ├─ project_fn()  ────────────► capture .login_ui, .load_modules_UIs (du projet)
 ├─ add_cookie_handlers() (pkg cookies)
 ├─ [login manuel]  read_users_auth_cached?* / s3readRDS users_auth
 │     └─ perform_login() ──► cookie_set_user() ──► {DBI|.local_sessions|s3saveRDS} + set_cookie()
 │     └─ cookie_validator_delete(except=, user_ids=)   (invalide les autres sessions)
 ├─ [auto-login]  cookie_auto_login() ──► get_cookie() + parse_cookie_value() + get_fingerprint()
 │     └─ read_users_auth_cached() ──► {cache .users_auth_cache | s3readRDS}
 │     └─ perform_login()
 ├─ [logout]  perform_logout() ──► {DELETE|.local_sessions|s3delete} + cookie_remove_user() + global `sessions`
 └─ [vérifs périodiques]  s3exist/DBI sur session/{userID}__{token}.rds

mod_config_server()
 └─ protegR2_fct_change_pwd() / création / rôles ──► write_users_auth() ──► s3saveRDS + maj cache

permissions (côté package client)
 build_user_permissions() ──► DBI (groupes + protegr2_user_id) + s3db::db_get_user_config()
 has_permission() / assert_permission() ──► lecture config_user imbriqué
```

\* Le login manuel lit `users_auth` **frais** (pas le cache) — asymétrie sécurité de P5.

---

## 5. Inventaire des exports (entrée de l'audit Phase F)

40 exports. **Méthode d'audit** : pour chaque export, `grep` de son usage (a) dans
le `R/` du package, (b) dans les projets clients. Heuristique de Hugo : usage
**uniquement interne** → candidat à dé-exporter — **mais toujours demander à Hugo**
(⚠️ `protegR2_ui` / `protegR2_server` ne sont JAMAIS renommés).

Regroupement des exports :

| Groupe | Exports | Statut public présumé |
|---|---|---|
| **Cœur** | `protegR2_ui`, `protegR2_server` | public — **jamais renommer** |
| **Init/setup** | `protegR2_init*` (×6), `protegR2_setup`, `protegR2_build_local_users`, `protegR2_local_config` | public (scripts de setup projet) |
| **Permissions** | `has_permission`, `assert_permission`, `build_user_permissions` | public (packages clients) |
| **Config user** | `get_user_config`, `set_user_config` | public (modules projet) |
| **Module config** | `mod_config_ui1..4`, `mod_config_server` | public (load_modules du projet) |
| **UI helpers** | `protegr2_layout_controls`, `protegr2_lang_dropdown`, `protegr2_badge_button`, `protegr2_update_badge`, `protegr2_dropdown_panel`, `theme_avn` | public (templates) |
| **Vérif** | `protegR2_startup_check` | public (global.R projet) |
| **Démos** (~7 scénarios, 15 fns) | `mod_demo1/2`, `mod_demo_subitem1/2`, `mod_fillable`, `mod_demo_sidebar_filter/content`, `mod_demo_sidebar_server`, `mod_user_config`, `mod_demo_airplane` | **public — export nécessaire** : appelés en bare par le code copié dans le projet (`protegR2_load_modules_servers.R` + templates de layout). 5 paires ui/server + 3 UI-only (`mod_demo2_ui`, `mod_demo_sidebar_filter/content_ui`) + `mod_demo_subitem2` + 1 server partagé. Pas des candidats à dé-exporter. |

> ⚠️ Incohérence de casse à harmoniser (Phase F) : `protegR2_*` vs `protegr2_*`
> (ex. `protegR2_init` vs `protegr2_badge_button`).

---

## 6. Carte du stockage

| Backend | Sessions | users_auth | config_global | config_user |
|---|---|---|---|---|
| **s3** | `session/{userID}__{token}.rds` | `config_files/users_auth.rds` | `config_files/config_global.rds` | `config_files/config_user/{username}.rds` |
| **postgres** | table `protegr2.sessions` | (reste sur S3 + cache `.users_auth_cache`) | (S3) | table `protegr2.config_user` (JSONB) |
| **local** | env `.local_sessions` | `config_global$protegR2$local_users_auth` | en mémoire | — (read-only) |

Permissions (mbhlcore) : tables `personnel`, `permission_groups`,
`permission_group_items`, `personnel_permission_groups`.

Envs en mémoire (process R) : `.local_sessions`, `.users_auth_cache`, et le global
**`sessions`** (suivi des sessions Shiny actives, défini dans le `global.R` du projet).

---

## 7. Filet de tests (contrats de fonctions)

111 tests (`tests/testthat/`) documentent les contrats par backend. Couvrent :
helpers cookie, cache users_auth, `cookie_validator_delete` / `cookie_set_user` /
`cookie_auto_login` (3 backends), `perform_login` / `perform_logout`, permissions,
`get/set_user_config`. **Non couvert** : `increment_failures`, `get_fingerprint`,
`check_host_access`, `protegR2_fct_validate_password`, et l'intégration du serveur
(observeEvents). Voir plan.md §2.8.
