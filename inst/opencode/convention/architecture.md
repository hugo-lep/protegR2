# Architecture de protegR2 — carte du package

> **Rôle** : index statique du package — **où sont les choses** (carte fichier →
> fonctions, inventaire des exports, graphe de dépendances). Ce document est la
> référence de repérage, référencée par les docs de fonctionnement.
>
> **Public** : dev / agent de protegR2 (convention interne, pas projet hôte).
>
> **Docs complémentaires** (comment ça marche) : [`protegR2.md`](protegR2.md)
> (fonctionnement interne), [`auth_session_flow.md`](auth_session_flow.md)
> (flux auth + sessions), [`layout_architecture.md`](layout_architecture.md)
> (multi-layout), [`config_system.md`](config_system.md) (config_global),
> [`postgres_conventions.md`](postgres_conventions.md) (schéma `protegr2`).

---

## 1. Carte fichier → fonctions

Légende : **🔓 exporté** · 🔒 interne (`@noRd`). Les fichiers sont classés par
leur préfixe (taxonomie post-split).

### UI & orchestration serveur
| Fichier | Fonctions | Rôle |
|---|---|---|
| **100_protegR2_ui.R** | 🔓 `protegR2_ui` | Wrapper UI neutre (`tagList`) |
| **100_protegR2_server.R** | 🔓 `protegR2_server` | Orchestrateur serveur (mince) |
| **100_server_blocks.R** | 🔒 `server_logout`, `server_language`, `server_client_ip`, `server_login`, `server_auto_login`, `server_render_main`, `server_url_restore`, `server_theme`, `server_session_checks` | Blocs réactifs extraits (login, auto-login, renderUI, URL, thème, vérifs) |

### Modules
| Fichier | Fonctions | Rôle |
|---|---|---|
| **200_config.R** | 🔓 `mod_config_ui1..4`, `mod_config_server` | Module config (admin/super_admin/dev/self) |
| **200_config_fcts.R** | 🔒 `protegR2_fct_validate_password`, `protegR2_fct_change_pwd` | Helpers du module config |
| **300_demo.R** | 🔓 15 modules `mod_demo*`, `mod_fillable*`, `mod_user_config*`, `mod_demo_airplane*` | Modules de démo / exemples |

### `model_` — accès aux données
| Fichier | Fonctions | Rôle |
|---|---|---|
| **model_session.R** | 🔒 `cookie_set_user`, `cookie_auto_login`, `cookie_validator_delete`, `cookie_remove_user`, `cookie_activity_timestamp` | Stockage des sessions (3 backends) |
| **model_users_auth.R** | 🔒 `read_users_auth_cached`, `write_users_auth` ; **env `.users_auth_cache`** | Accès users_auth + cache |
| **model_user_config.R** | 🔓 `get_user_config`, `set_user_config` | Config utilisateur (overrides / préférences) |

### `service_` — logique métier
| Fichier | Fonctions | Rôle |
|---|---|---|
| **service_auth.R** | 🔒 `perform_login`, `perform_logout`, `increment_failures`, `check_host_access` | Orchestration login/logout + helpers |
| **service_permissions.R** | 🔓 `build_user_permissions`, `has_permission`, `assert_permission` ; 🔒 `.insert_permission` | Moteur de permissions |
| **service_fingerprint.R** | 🔒 `get_fingerprint`, `fetch_client_ip` | Fingerprint IP/User-Agent |

### `helpers_` — utilitaires partagés
| Fichier | Fonctions | Rôle |
|---|---|---|
| **helpers_cookie.R** | 🔒 `make_cookie_value`, `parse_cookie_value` | Format du cookie (pur) |
| **helpers_ui.R** | 🔓 `protegr2_layout_controls`, `protegr2_lang_dropdown`, `protegr2_dropdown_panel` ; 🔒 `protegR2_make_theme`, `protegR2_splash_ui` | Composants & écrans UI |
| **helpers_badge.R** | 🔓 `protegr2_badge_button`, `protegr2_update_badge` ; 🔒 `protegr2_badge_dependency` | Bouton à badge animé |

### Init / divers
| Fichier | Fonctions | Rôle |
|---|---|---|
| **protegR2_init.R** | 🔓 `protegR2_init`, `protegR2_init_project`, `protegR2_init_layout`, `protegR2_init_users`, `protegR2_init_postgres`, `protegR2_setup`, `protegR2_init_config_global` ; 🔒 `update_config_global_s3` | Initialisation / setup |
| **protegR2_local.R** | 🔓 `protegR2_build_local_users`, `protegR2_local_config` ; 🔒 `protegR2_local_users_default`, `.local_config_user_default` ; **env `.local_sessions`** | Backend local (test/démo) |
| **protegR2_startup_check.R** | 🔓 `protegR2_startup_check` | Validation au démarrage |
| **project_fn.R** | 🔒 `project_fn`, `project_var` | Pont package ↔ projet |
| **theme_avn.R** | 🔓 `theme_avn` | Thème bslib |

`make_tr` (i18n) est **importé de `utilsHL`**, pas défini ici.

---

## 2. Inventaire des exports (entrée de l'audit)

**43 exports** (état actuel du `NAMESPACE`). **Méthode d'audit** : pour chaque
export, `grep` de son usage (a) dans le `R/` du package, (b) dans les projets
clients. Heuristique : usage **uniquement interne** → candidat à dé-exporter —
**mais toujours demander à Hugo** (⚠️ `protegR2_ui` / `protegR2_server` ne sont
**jamais** renommés).

| Groupe | Exports | Statut public présumé |
|---|---|---|
| **Cœur** | `protegR2_ui`, `protegR2_server` | public — **jamais renommer** |
| **Init/setup** | `protegR2_init`, `protegR2_init_project`, `protegR2_init_layout`, `protegR2_init_users`, `protegR2_init_postgres`, `protegR2_setup`, `protegR2_init_config_global`, `protegR2_build_local_users`, `protegR2_local_config` | public (scripts de setup projet) |
| **Permissions** | `has_permission`, `assert_permission`, `build_user_permissions` | public (packages clients) |
| **Config user** | `get_user_config`, `set_user_config` | public (modules projet) |
| **Module config** | `mod_config_ui1..4`, `mod_config_server` | public (load_modules du projet) |
| **UI helpers** | `protegr2_layout_controls`, `protegr2_lang_dropdown`, `protegr2_badge_button`, `protegr2_update_badge`, `protegr2_dropdown_panel`, `theme_avn` | public (templates) |
| **Vérif** | `protegR2_startup_check` | public (global.R projet) |
| **Démos** (15 fns) | `mod_demo1_ui/server`, `mod_demo_subitem1_ui/server`, `mod_demo2_ui`, `mod_demo_subitem2`, `mod_fillable_ui/server`, `mod_demo_sidebar_filter/content_ui`, `mod_demo_sidebar_server`, `mod_user_config_ui/server`, `mod_demo_airplane_ui/server` | **public — export nécessaire** : appelés en bare par le code copié dans le projet (`protegR2_load_modules_servers.R` + templates). Pas des candidats à dé-exporter. |

> ⚠️ Incohérence de casse à harmoniser : `protegR2_*` vs `protegr2_*`
> (ex. `protegR2_init` vs `protegr2_badge_button`).

---

## 3. Graphe de dépendances (chaînes clés)

```
protegR2_server()
 ├─ project_fn()  ────────────► capture .login_ui, .load_modules_UIs (du projet)
 ├─ add_cookie_handlers() (pkg cookies)
 ├─ [login manuel]  read_users_auth_cached()?* / s3readRDS users_auth
 │     └─ perform_login() ──► cookie_set_user() ──► {DBI|.local_sessions|s3saveRDS} + set_cookie()
 │     └─ cookie_validator_delete(except=, user_ids=)   (invalide les autres sessions)
 ├─ [auto-login]  cookie_auto_login() ──► get_cookie() + parse_cookie_value() + get_fingerprint()
 │     └─ read_users_auth_cached() ──► {cache .users_auth_cache | s3readRDS}
 │     └─ perform_login()
 ├─ [logout]  perform_logout() ──► {DELETE|.local_sessions|s3delete} + cookie_remove_user() + global `sessions`
 └─ [vérifs périodiques]  s3exist/DBI sur session/{userID}__{token}.rds

mod_config_server()
 └─ protegR2_fct_change_pwd() / création / rôles ──► write_users_auth() ──► s3saveRDS + maj cache

permissions (moteur générique protegR2)
 build_user_permissions() ──► group_members / group_permissions (OU) + get_user_config() (overrides)
 has_permission() / assert_permission() ──► lecture config_user imbriqué
```

\* Le login manuel lit `users_auth` **frais** (pas le cache) — asymétrie sécurité de P5.