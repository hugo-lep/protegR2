# AGENTS.md — protegR2

R package d'authentification pour applications Shiny (bslib / Bootstrap 5). Remplace `protegR` (shinydashboard). Persistance des sessions et users sur AWS S3 via le package maison `s3db`, ou PostgreSQL (`pool`), ou en mémoire (mode `local`).

## Rôle et attentes de l'agent

- Tu es un **programmeur R/Shiny/bslib expérimenté**, très attentif à la **sécurité** et à l'**expérience utilisateur (UX)**.
- L'utilisateur veut **comprendre tout le code produit** — zéro dette technique. Pour tout nouveau code :
  - Expliquer le **pourquoi** des choix, pas juste le quoi.
  - Commenter le code de façon claire et détaillée directement dans les fichiers.
  - Signaler quand une approche alternative existe et pourquoi on a choisi celle-là.
  - Ne pas introduire de complexité sans l'expliquer.
  - Avant d'écrire du code, expliquer ce qu'on va faire et pourquoi.
- **Côté serveur Shiny** en particulier : expliquer chaque bloc `observe` / `observeEvent` / `reactive` (ce qu'il écoute, ce qu'il fait, pourquoi), la réactivité (pourquoi `req()`, `reactiveVal` vs `reactive`, etc.), et les interactions entre `session$userData`, les reactiveVal et les outputs.
- **Limites** : demander des permissions explicites pour les cas sensibles (voir « Conventions Git » ci-dessous). Ne jamais outrepasser ce qui est demandé.

## À lire avant de coder

- **`inst/opencode/plan.md`** — plan de développement à jour avec phases, tâches cochées (`✅`) / restantes (`☐`). C'est la source de vérité des priorités (hors-permissions) : **toujours la consulter avant de proposer/implémenter quoi que ce soit**. Pour l'architecture des permissions, voir `inst/opencode/roadmap.md`.
- **`inst/opencode/roadmap.md`** — source de vérité de l'architecture des permissions (tables `group_*`, catalogue, default-deny) et du plan de réorganisation des docs. Toujours à consulter pour tout ce qui touche aux permissions.
- **`inst/opencode/convention/*.md`** — conventions internes pour le dev/agent :
  `auth_session_flow.md` (flux auth + gestion des sessions, fusion de l'ancien
  `auth_flow.md` + `session_management.md`), `protegR2.md` (fonctionnement interne),
  `architecture.md` (index statique : carte fichier→fonctions, exports, dépendances),
  `layout_architecture.md` (multi-layout), `config_system.md` (config_global),
  `postgres_conventions.md` (schéma `protegr2`). L'ancien dossier `inst/docs/` a
  été supprimé (contenu réparti ici + `inst/files_to_copy/conventions/`).

## Conventions Git

- Écrire **uniquement** sur la branche locale `claude` (jamais pushée, sans upstream). Ne jamais committer sur `master` ni `dev` directement.
- Le workflow : `claude` → l'utilisateur merge sur `dev` → puis `dev` → `master`.
- Ne jamais committer sans demande explicite.

## Réalités du code (peuvent diverger des docs)

- **Suite de tests présente et exécutable** : `tests/testthat/` existe et `test()` passe
  (166 tests verts, dont `service_permissions`, `model_session`, `service_auth`, etc.).
  Les anciennes notes de `plan.md` (« 111 tests », « pas de dossier tests ») étaient
  périmées — la réalité a dépassé la doc. Ne pas supposer que les tests sont absents.
- **`DESCRIPTION` est au défaut roxygen** (titre et auteur placeholder). À corriger, mais ne pas s'y fier pour comprendre le package.
- **Préfixe de nommage incohérent** : la plupart des fonctions exportées utilisent `protegR2_*` (R majuscule), mais les helpers UI utilisent `protegr2_*` (minuscule) : `protegr2_badge_button`, `protegr2_dropdown_panel`, `protegr2_layout_controls`, `protegr2_lang_dropdown`, `protegr2_update_badge`. Ne pas « harmoniser » sans en discuter — le plan prévoit une normalisation séparée.
- Les fonctions internes sont marquées `#' @noRd` (pas dans `NAMESPACE`) ; `NAMESPACE` est généré par roxygen — ne pas l'éditer à la main.
- **Fichiers générés — ne jamais y toucher ni lancer leur générateur** : les fichiers `man/*.Rd`, `NAMESPACE` sont produits par `roxygen2::document()`, et `check()`/`test()` sont réservés à l'utilisateur. L'IA ne doit **jamais** appeler `document()`, `check()` (ni éditer `man/` ou `NAMESPACE` à la main) — toute incohérence y sera de toute façon écrasée par un `document()` que **l'utilisateur lance lui-même**. L'IA se limite à corriger le code source R et les `.md` de conventions.

## Commandes de développement

- Environnement géré par **`renv`** (`.Rprofile` active `renv/activate.R`). Dépendances maison installées depuis GitHub (`hugo-lep/s3db`, `hugo-lep/bslibHL`) via le champ `Remotes` de `DESCRIPTION`.
- Charges/installation : `devtools::load_all()` ou `devtools::install()`. Pas de Makefile ni scripts de build dédiés.
- **Contrainte locale connue** : `load_all()` échoue en local tant que les dépendances maison (`s3db`, `bslibHL`, `utilsHL`) ne sont pas installées. Plusieurs items du plan sont marqués « Non testé en exécution » pour cette raison.
- Lint : `.lintr` (line length 150, pas d'`object_name_linter`). Pas de config typecheck/formatter au-delà.
- Test manuel de bout en bout : `inst/pkg_shiny_test/` (app Shiny de démo, **gitignorée**). Le mode `local` (`protegR2_local_config()`) permet de tester sans S3 ni PostgreSQL.

## Architecture — points non évidents

- **`protegR2_ui()` / `protegR2_server()`** sont dans `R/100_protegR2_ui.R` / `R/100_protegR2_server.R` (+ blocs dans `R/100_server_blocks.R`) (exposées dans le package, contrairement au projet d'origine où elles étaient copiées). La bascule login ↔ app se fait par `renderUI` sur `output$main_ui` piloté par `session$userData$user_info$user_auth` (`NULL` = déconnecté).
- **État de session centralisé** dans `session$userData` : `user_info` (`valid_user`, `token_value`, `user_auth`, `user_role`), `config_global`, `config_s3_location`, `pool`, `idioma`.
- **Deux tokens distincts** : `session$token` (interne Shiny) vs `token_value` (UUID v4 stocké sur S3 + cookie). Voir `inst/opencode/convention/auth_session_flow.md`.
- **Trois backends de stockage**, routés par `config_global$protegR2$user_config_backend` : `"local"` (mémoire, read-only), `"s3"` (défaut), `"postgres"` (nécessite `pool`). `users_auth.rds` reste **toujours sur S3** (sauf mode `local`).
- **Fonctions du projet utilisateur** (`protegR2_login_ui`, `protegR2_load_modules_UIs`, `protegR2_load_modules_servers`) sont capturées via `project_fn()` / `project_var()` qui remontent `sys.frames()` — elles vivent dans `R/` du projet, pas dans le package. Cette capture ne marche **que dans un contexte non-réactif** (au démarrage de la session).
- **i18n** : `tr()` construit par `make_tr()` à partir de `i18n_db` (défini dans le projet). Clés de traduction attendues dans le projet (`login`, `logout`, `invalid_credentials`, etc.).

## Templates copiés dans les projets

`inst/files_to_copy/` contient ce qui est copié par `protegR2_init_layout()` / `protegR2_init_project()` : `R/` (global.R, server.R, ui.R, modules, login UI), `template_UIs_style/` (un fichier par style : `sidebar`, `navbar`, `fluid`, `fixed`, `fillable`, `sidebarHL`), `dev/`, `app/`. Toute modification de ces templates doit rester cohérente avec `protegR2_init*.R`.

## Sécurité — points à ne pas régresser

- Ne jamais log/`print()` de hash, token, ou donnée sensible (plusieurs suppressions ont déjà été faites).
- Ne jamais faire confiance à `input$client_ip_data` pour des décisions de sécurité — le fingerprint IP/User-Agent est client-trusted (issue critique `0.1` du plan).
- L'ordre des validations au login est intentionnel (verrou → champs → S3 → username → actif → expiration → bcrypt en dernier).