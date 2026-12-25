# Plan de développement — protegR2

> **Principe de priorisation**
> 1. Ce qui a un impact structurel sur le reste du code passe en premier
> 2. Être fonctionnel le plus rapidement possible
> 3. Les fonctionnalités optionnelles s'ajoutent après
> 4. Les améliorations à réévaluer vont à la fin

> **Review critique (mai 2026)** : code mature pour un package personnel, vraie compréhension de Shiny et de l'auth,
> mais 4 issues 🔴 Blocking identifiées (Phase 0) + dette technique sérieuse (monolithe `protegR2_server`, tests absents).
> Note : **B+ pour un outil personnel mature, C avec dette à régler pour du code d'auth en production**.
> Ordre recommandé : Phase 0 → 1 → 2 → 2.8 (tests) → 2.9 (refactor) → 3 → reste.

> **⛔ Permissions granulaires** : voir **`inst/opencode/roadmap.md`** — c'est là que vit
> l'architecture décidée (tables `group_permissions` / `group_members`, catalogue
> `inst/data/permissions.rds`, default-deny, groupes OU, overrides, blob `config_user`).
> Le plan ci-dessous ne couvre **que** le développement hors-permissions. La Phase 6
> historique (ancien système `mbhlcore` / JSONB unique) est **remplacée** par le roadmap.

> **Note organisation (déc. 2026)** : ce fichier a été déplacé de `inst/package_dev/` vers
> `inst/opencode/` (dossier de travail agent). Les priorités de dev et l'architecture des
> permissions sont alignées : consulter `roadmap.md` pour les permissions, ce fichier pour
> le reste.

---

## Priorités immédiates — Impact sur le code en cours

> Ces points sont traités **avant** la Phase 0 (sécurité) car ils ont un impact
> direct sur ce qui est codé en ce moment dans les packages clients.

### P1 — Thème : toggle dark/light vs thème fixe ✅ (implémenté)

`config_global$protegR2$light_dark` contrôle le comportement :

```r
# Thème fixe (défaut) — aucun toggle visible
light_dark = FALSE
theme = theme_avn()   # ou tout autre bs_theme() personnalisé

# Toggle disponible pour chaque utilisateur
light_dark = TRUE
theme = theme_avn()   # un seul bs_theme portant les deux modes dark/light
```

**Architecture retenue : un thème, deux modes via `data-bs-theme`.**
`theme_avn()` (défini dans `R/theme_avn.R`) retourne un seul `bs_theme()` dont les
règles CSS sont scopées sous `[data-bs-theme='dark']` / `[data-bs-theme='light']`.
La bascule se fait en posant cet attribut sur `<html>` — instantané, zéro rechargement
de feuille CSS, aucun conflit avec les modals Bootstrap.

Si `light_dark = FALSE` : thème unique injecté via `bootstrapLib(theme)`, aucun toggle.
Si `light_dark = TRUE` : toggle `actionButton` dans le header du template, préférence
sauvegardée dans `config_user$protegr2$dark_mode` (S3 ou postgres selon `user_config_backend`).

- [x] `R/theme_avn.R` : `theme_avn()` — un seul `bs_theme()`, modes dark/light via `bs_add_rules()`
- [x] `protegR2_ui()` : `bootstrapLib(theme)` + handler JS `set_data_bs_theme` + `data-bs-theme="dark"` initial
- [x] `protegR2_server()` : `session$userData$theme_bs` (un seul thème, remplace `theme_dark_bs`/`theme_light_bs`)
- [x] `observeEvent(user_auth())` : restauration au login via `session$sendCustomMessage("set_data_bs_theme", mode)`
- [x] `observeEvent(input$dark_mode_toggle)` : bascule via `sendCustomMessage` + sauvegarde dans `config_user`
- [x] `protegR2_make_theme()` : simplifié — retourne `theme_avn()` par défaut si `theme_spec = NULL`
- [x] Tous les templates (sidebar, navbar, fluid, fixed, fillable, sidebarHL) : `theme = session$userData$theme_bs`
- [x] `inst/files_to_copy/R/global.R` : section thème mise à jour (`theme = theme_avn()`)


### P2 — Clarification `config_user` backend

`user_config_backend` dans `config_global` détermine où sont stockées les préférences :

| Valeur | Stockage | Usage |
|---|---|---|
| `"none"` | Rien | App simple, tous identiques sauf rôle |
| `"s3"` | `config_files/config_user/{username}.rds` | Sans postgres |
| `"postgres"` | Table `protegr2.user_config` (JSONB) | Avec postgres, latence ~1ms |

- [x] Implémenté dans `R/model_user_config.R` (`get_user_config()` / `set_user_config()`)
- [ ] ❓ **À clarifier** : quand `user_config_backend = "none"`, le toggle dark/light
  fonctionne dans la session mais la préférence n'est pas persistée — comportement
  acceptable ou faut-il forcer `light_dark = FALSE` si backend = "none" ?

> **Renommages de nommage à faire séparément (ne pas mélanger avec le dev en cours)** :
> - [ ] Renommer la variable `config_global$protegR2$user_config_backend` →
>       `app_config_backend` (c'est un choix d'**application** — où stocker `config_user`,
>       pas vraiment « user »). Présent dans : `model_user_config.R`, `permissions.R`,
>       `100_server_blocks.R`, templates `01_protegR2_start_*.R`, `protegR2_local.R`,
>       docs de conventions.
> - [ ] (Éventuellement, plus tard) Renommer la table postgres `protegr2.user_config` →
>       `protegr2.config_user` (cohérence avec la variable R `config_user`). ⚠️ Breaking
>       change DB → migration à prévoir pour les projets existants. À faire séparément,
>       PAS avec le dev des permissions en cours.
>   (Décision : on ne fait AUCUN de ces renommages maintenant — trop de changements en cours.)


### P3 — Flag `user_permissions` dans `config_global`

> **Déplacé vers le roadmap** (architecture des permissions). Le flag
> `config_global$protegR2$user_permissions` (TRUE/FALSE) y est documenté comme
> **point d'activation** (roadmap.md → « Point d'activation »). Voir `roadmap.md`.

### P4 — UX au refresh : supprimer le flash de la page de login *(assez tôt, pas immédiat)*

**Problème** : au refresh, l'utilisateur déjà connecté voit brièvement (~1-2 s) la page
de login avant que l'auto-login ne valide le token et n'affiche l'app. Cause : dans le
`renderUI`, `user_auth()` vaut `NULL` au démarrage — état qui mélange « je vérifie
encore » et « confirmé non connecté » → la page de login est rendue par défaut.

**Solution** : état d'authentification à trois valeurs au lieu du binaire NULL/username.

```r
auth_status <- reactiveVal("checking")   # "checking" | "in" | "out"
```

- L'observe d'auto-login le résout :
  - aucun cookie       → `"out"` immédiatement (zéro appel réseau)
  - cookie valide      → `"in"`
  - cookie invalide/expiré → `"out"`
- `perform_logout()` force `"out"`
- `renderUI` : `switch(auth_status(), checking = splash_ui(), \`in\` = app, out = login)`

**À ne PAS faire** : rendre l'app de façon optimiste avant confirmation du token —
flasherait du contenu protégé puis rebondirait au login. Le splash respecte la frontière
« contenu protégé après confirmation serveur uniquement ».

- [x] `auth_status` reactiveVal à 3 états dans `session$userData$user_info`
- [x] Résolution dans l'observe d'auto-login (succès → "in" ; NULL/host refusé → "out")
- [x] `perform_logout()` → `auth_status("out")`
- [x] `splash_ui()` : `R/helpers_ui.R` — spinner CSS + titre app, theme-aware
      (`var(--bs-body-bg)` / `--bs-primary`), **sans image**
- [x] `renderUI` : 3 voies sur `auth_status` (checking=splash / out=login / in=app)
- [x] Vérifier l'interaction avec `just_logged_out` (perform_logout pose "out" ;
      observe bloqué tant que just_logged_out TRUE)

**Implémenté (juin 2026).** Découverte clé : `cookies::get_cookie()` lit le cookie
depuis `session$request` (en-tête HTTP) tant que `input$cookies_ready` n'est pas
TRUE → le cookie est disponible dès le 1er passage, donc la branche "out" est
**fiable** sans attendre de round-trip JS. Point d'attention couvert : **tous** les
`user_auth(NULL)` mid-session (2 vérifs périodiques + logout + code mort) posent aussi
`auth_status("out")`, sinon le renderUI (qui lit auth_status) montrerait l'app après une déconnexion.
- [ ] ⚠️ **Non testé en exécution** (load_all bloqué par déps maison en local).

---

### P5 — Cache de `users_auth.rds` : latence réelle au refresh ✅

**Problème** : `users_auth.rds` vit toujours sur S3 (source de vérité de l'auth,
quel que soit le backend) et est relu à **chaque auto-login** (refresh / nouvel
onglet / reconnexion) → un GET S3 ~100-300ms par refresh, **même sur postgres**
(la session est en DB mais users_auth reste sur S3).

**Solution** (implémentée juin 2026) — `R/model_users_auth.R` :
- Cache mémoire au niveau du processus (`.users_auth_cache`).
- **Write-through update** : `write_users_auth()` est le **point d'écriture unique** —
  écrit sur S3 PUIS met à jour le cache.
- **Asymétrie sécurité** : auto-login → `read_users_auth_cached()` (fréquent,
  non-critique) ; **login manuel → lecture S3 directe inchangée** (critique).
- **TTL** `config_global$protegR2$security$users_auth_cache_ttl_s` (défaut 30s).

- [ ] ⚠️ **Non testé en exécution** (load_all bloqué par déps maison en local).

---

## Phase 0 — Sécurité critique (issues bloquantes identifiées par review)

> **Source** : review critique de mai 2026. Ces issues sont classées **Blocking**.

### 0.1 🔴 Fingerprint client-trusted — vulnérabilité réelle
*Référence : `R/service_fingerprint.R`*

- [ ] **Problème** : `ip` et `user_agent` viennent de `input$client_ip_data`, un input
      Shiny modifiable côté client. Un attaquant qui vole un cookie peut injecter ses
      propres valeurs pour matcher le fingerprint stocké et bypasser la vérification.
- [ ] **Solution** : récupérer l'IP côté serveur via `session$request$HTTP_X_REAL_IP`
      (ou `REMOTE_ADDR` en local), ne plus faire le round-trip JS pour ces données
      critiques. `fetch_client_ip()` peut rester pour des données non-sécuritaires.
- [ ] **Reclassement** : passer de 🟡 Modéré à 🔴 Critique (déjà noté dans AGENTS.md,
      section « Sécurité — points à ne pas régresser »).

### 0.2 🔴 Scan S3 O(n) au login — `cookie_validator_delete()` ✅
*Référence : `R/model_session.R`*

- [x] **Problème** : au login, lit **tous les fichiers de session** sur S3 pour trouver
      ceux du username. 100 sessions actives = 100 lectures S3 par login.
- [x] **Solution** (Option A, par `userID`) : fichiers S3 nommés `session/{userID}__{token}.rds`.
      Invalidation via `s3list_HL(prefix = "session/{userID}__")` — sans lire le contenu
      d'aucun fichier (O(k) au lieu de O(n)).
- [x] **Implémenté** (juin 2026) : cookie `{userID}__{token}`, helpers `make_cookie_value()`
      / `parse_cookie_value()`. Sites touchés : `cookie_set_user`, `cookie_auto_login`,
      `cookie_validator_delete` (param `user_ids`), 2 vérifs périodiques, `perform_logout`.
- [ ] ⚠️ **Non testé en exécution** — à valider : login/logout/auto-login en mode S3.

### 0.3 🔴 Scan S3 O(n) au logout — `perform_logout()`
*Référence : `R/service_auth.R`*

- [ ] **Problème** : lit toutes les sessions pour identifier les expirées à chaque logout.
- [ ] **Solution** : déplacer le nettoyage des tokens expirés dans un job périodique
      distinct (cron, ou un `invalidateLater()` long côté serveur).

### 0.4 🔴 Race condition au login concurrent ✅
*Référence : `R/100_protegR2_server.R` (login manuel), `R/model_session.R` (cookie_validator_delete)*

- [x] **Problème** : entre `cookie_validator_delete()` et `perform_login()`, fenêtre où
      **toutes** les sessions de l'utilisateur sont invalides.
- [x] **Solution** : créer le nouveau token **avant** d'invalider les anciens —
      `perform_login()` puis `cookie_validator_delete(..., except = token_value)`.
- [x] **Implémenté** (juin 2026) : `cookie_validator_delete()` gagne `except = NULL`, géré
      dans les 3 backends. Ordre inversé. L'appel admin de `200_config.R` garde
      `except = NULL` → supprime toutes les sessions.

---

## Phase 1 — Corrections structurelles (avant tout le reste) ✅

### 1.1 Sécurité — données de session ✅
- [x] Retirer `hash_password` du fichier de session S3 dans `cookie_set_user()`
- [x] Retirer tous les `print()` qui exposent des données sensibles (hash, tokens)
- [x] Vérifier que `cookie_auto_login()` fonctionne toujours sans le hash

### 1.2 Architecture multi-layout — paramètre `style` ✅
- [x] Définir le paramètre `style` dans `protegR2_ui()`
- [x] `protegR2_load_modules_UIs()` retourne une liste de `nav_panel()` compatible tous styles
- [x] Documenter la convention (l'utilisateur ne passe que des `nav_panel()`)

---

## Phase 2 — Migration bslib (rendre le package fonctionnel)

### 2.1 Page de login ✅
- [x] Réécrire `protegR2_login_ui.R` avec bslib : `card()` centré sur fond plein écran
- [x] Fond personnalisable (image de fond, couleurs) via CSS
- [x] Formulaire : username, password, bouton login
- [x] Support touche `Enter` pour soumettre
- [x] Aucun sidebar/navbar — page indépendante du layout choisi

### 2.2 Réécriture de `protegR2_ui()` ✅
- [x] Remplacer `dashboardPage()`/`dashboardHeader()`/`dashboardSidebar()`/`dashboardBody()` par bslib
- [x] Implémenter les styles via `navset_*` dans un `page_fluid()` universel
- [x] Bouton logout en position fixe (haut droite, z-index 9998)
- [x] Sélecteur de langue optionnel (`idioma = TRUE/FALSE`)
- [x] Injection script Google Analytics si `config_global$ga_id` présent
- [x] Handler JS `forceDisconnect` pour déconnexion forcée
- [x] Basculer entre page login et app via `renderUI()` selon `user_auth()`

### 2.3 Réécriture de `protegR2_server()` + `protegR2_load_modules_UIs()` ✅
- [x] Remplacer `add_mod_ui()` / `add_mod_ui_sub()` par des `nav_panel()` / `nav_menu()`
- [x] Navigation conditionnelle selon le rôle (4 niveaux)
- [x] **Correction bug critique** : `user_auth()` n'était jamais mis à jour après login
- [x] **Protection brute force** : helper `increment_failures()` + verrou 30s après 5 tentatives
- [x] Ordre de validation login optimisé (verrou → champs → S3 → username → actif → expiration → bcrypt)
- [x] Clés i18n ajoutées : `invalid_credentials`, `empty_fields`, `inactive_account`, `expired_account`, `too_many_attempts`

### 2.3d Restructuration de `config_global` ✅
- [x] Structure décidée pour `config_global$protegR2` (voir `inst/opencode/convention/config_system.md`)
- [x] Mettre à jour toutes les références dans le code + templates
- [x] ⚠️ Breaking change — fait avant de multiplier les projets en production
- [x] **Testé avec le projet finance** — migration validée

### 2.3c Corrections techniques issues de l'audit + mineures en attente
- [x] **🔴 Bug — handler `forceReload` manquant** : `perform_logout()` utilisait
      `forceReload` mais `protegR2_ui()` ne définit que `forceDisconnect`. Corrigé.
- [x] **🟡 Préservation de l'onglet au changement de langue** : résolu via
      `isolate(getQueryString())$page` dans `renderUI`.
- [ ] **⚪ Mineur — `timestamp_cookie_check` jamais mis à jour** : initialisé à
      `Sys.time()` mais aucun bloc ne l'écrit. À connecter ou supprimer.
- [x] **Cookie expiration** : `session_timeout_mins / (60 * 24)` — cookie aligné sur S3.
  - [ ] **À tester** : fraction de jour (ex. 0.021) respectée par le navigateur.
- [ ] **Vérification des fichiers template** : `inst/files_to_copy/R/global.R` sans
      références à shinydashboard.
- [ ] 🟠 **Longueur minimale des mots de passe** : passer de 5 à 12 caractères dans
      `protegR2_fct_validate_password()` (`R/200_config_fcts.R`).
- [ ] 🟡 **Nommage incohérent** : harmoniser `valid_user` / `valid_user_df` /
      `cookie_token` / `token_value`.
- [ ] 🟡 **Code mort à supprimer** : `cookie_activity_timestamp()` dans `R/model_session.R`.
- [ ] 🟡 **`utils::globalVariables(...)` éparpillé** : signaux que `dplyr` mange des
      warnings R CMD check. Mieux : `.data$username`.
- [ ] 🟡 **Doublon de commentaires** : bloc `══ Rendu principal ══` dupliqué.
- [ ] 🟡 **`DESCRIPTION` au défaut roxygen** : `Title: What the Package Does`,
      `Authors@R: Jane Doe`. À corriger.
- [ ] 🟡 **Validation `users_auth.rds`** : `validate_users_auth(df)` dans
      `protegR2_startup_check()`.
- [x] **`tryCatch` trop permissif** dans `cookie_auto_login()` : distinguer erreurs
      récupérables (NULL) des critiques (`warning()`).
- [x] **Validation de la config au démarrage** : `protegR2_startup_check(config_global, pool)`.
- [x] **Magic numbers non configurables** : lisent `config_global$protegR2$security`.
      Fallback `%||%`.

### 2.4 Gestion des sessions simultanées — popup forceDisconnect ✅
- [x] La session précédente détecte (~45s) que son token n'existe plus
- [x] Popup SweetAlert2 : "Votre session a été ouverte sur un autre appareil…"
- [x] Handler JS `forceDisconnect` : `alert()` → `Swal.fire()` avec fallback
- [x] Même handler réutilisé par `perform_logout()`

### 2.5 Restauration de la page au refresh ✅
- [x] `updateQueryString("?page=valeur", mode = "push")` dans `observeEvent(input$nav_tab, ...)`
- [x] `isolate(getQueryString())$page` lu dans `renderUI`, passé comme `selected =`
- [x] Fallback automatique vers le premier panel si `?page=` absent/inconnu
- [x] Convention : `nav_panel(value = "cle_stable", ...)` requis pour la langue

### 2.6 Template `sidebarHL` (bslibHL) ✅
- [x] `inst/files_to_copy/template_UIs_style/sidebarHL.R` créé
- [x] `protegR2_compat = TRUE` — remplace `protegr2_layout_controls()`
- [x] Config intégrée dans `hl_nav_group("Configuration")`
- [x] `id = "nav_tab"` — restauration d'onglet via URL
- [ ] **Dépendance** : nécessite `bslibHL` — à documenter dans les prérequis
- [ ] Tester end-to-end dans un projet réel

### 2.7 🟠 Verrou de compte persistant (brute force S3) — à discuter
- [ ] Colonne `locked_until` dans `users_auth.rds`
- [ ] Après N tentatives : écrire `locked_until` dans le fichier S3
- [ ] Vérification au login avant de lire le mot de passe
- [ ] Discuter : durée, tentatives, déblocage manuel

---

### 2.8 🔴 Tests automatisés (prérequis Phase 3)

> ✅ **Réalité (déc. 2026)** : la suite de tests **existe et passe** — `test()`
> donne 166 tests verts (dont `service_permissions`, `model_session`,
> `service_auth`, `model_user_config`, `100_server_blocks`, `helpers_cookie`).
> Les anciennes notes (« 111 tests », « pas de dossier tests ») étaient **périmées**.
> Cette section couvre l'**extension** de la couverture (nouvelles fonctions), pas la
> mise en place d'un framework.

- [x] Mettre en place `testthat` (`tests/testthat/`) — fait, suite verte
- [ ] **Fonctions à couvrir** (unitaires) :
  - [ ] `make_cookie_value` / `parse_cookie_value` (format `{userID}__{token}`)
  - [ ] `read_users_auth_cached` / `write_users_auth` (cache + write-through)
  - [ ] `cookie_validator_delete` — 3 backends (dont `except`, préfixe userID)
  - [ ] `cookie_set_user` / `cookie_auto_login` — 3 backends + sécurité
  - [ ] `perform_login` / `perform_logout` — 3 backends + `auth_status`
  - [ ] `get_user_config` / `set_user_config` — 4 backends
  - [ ] `has_permission` / `assert_permission` / `build_user_permissions`
        (selon l'archi du **roadmap**)
- [ ] **À couvrir en plus** :
  - [ ] `increment_failures()` — comptage, verrou, reset
  - [ ] `get_fingerprint()` — après correction Phase 0.1
  - [ ] `check_host_access()` — restricted_hosts, dev_access, override_host
  - [ ] `protegR2_fct_validate_password()` — longueur, correspondance
- [ ] Objectif : couvrir les chemins critiques de sécurité avant d'ajouter des fonctionnalités

### 2.9 🟠 Refactor `protegR2_server()` — ✅ **fait** (extraits dans `100_server_blocks.R`)
- [x] `server_login` — bloc observeEvent(input$login)
- [x] `server_auto_login` — observe() cookie auto-login
- [x] `server_session_checks` — observe() invalidateLater 45s + throttle
- [x] `server_render_main` — output$main_ui renderUI
- [x] `server_theme` / `server_url_restore` / `server_logout` / `server_language` / `server_client_ip`
- [x] `protegR2_server()` conservé comme orchestrateur mince
- [x] Chaque helper prend ses dépendances explicitement — pas de capture par closure

---

## Phase 3 — Modules de configuration (rôles & permissions)

> **⚠️ Prérequis** : relancer Phase 2.8 (tests) avant d'étendre le package d'auth.

> **Indépendante du moteur de permissions** (roadmap) : cette phase porte sur les
> **rôles** (`user`, `admin`, `super_admin`, `dev`), pas sur le système de
> permissions granulaires (`has_permission` / tables `group_*`). Elle peut donc
> avancer **sans attendre** le roadmap (phases B/C).

> **Note** : les modules `mod_config_ui1/2/3/4` (`R/200_config.R`) n'ont pas été testés
> depuis la migration bslib. Seuls les rôles `user` et `dev` ont été testés.

### 3.1 Structure rôles/permissions
- [ ] Les 4 rôles restent fixes : `user`, `admin`, `super_admin`, `dev`
- [ ] Les permissions (ce que chaque rôle voit/fait) stockées dans `config_global.rds` sur S3
- [ ] `protegR2_init_config_global()` mise à jour pour inclure les permissions par défaut
- [x] **Tester les 4 rôles** dans `inst/pkg_shiny_test/`
- [x] **Tester les mod_config en mode `s3`** — tous fonctionnels

### 3.2 Module config utilisateur (`mod_config_ui1` / `user`)
- [ ] Changement de mot de passe (propre compte)
- [ ] Affichage des infos de session
- [ ] Tester après migration bslib

### 3.3 Module config admin (`mod_config_ui2` / `admin`)
- [ ] Créer un `user`
- [ ] Reset de mot de passe pour `user` et `admin`
- [ ] Liste des utilisateurs actifs

### 3.4 Module config super_admin (`mod_config_ui3` / `super_admin`)
- [ ] Créer un `admin`
- [ ] Activer / désactiver un compte
- [ ] Modifier la date d'expiration

### 3.5 Module config dev (`mod_config_ui4` / `dev`)
- [ ] Créer un `super_admin`
- [ ] Accès à la configuration globale (`config_global`)
- [ ] Vue des sessions actives

---

## Phase 4 — Fonctionnalités optionnelles

### 4.1 Audit log
- [ ] Enregistrer sur S3 : chaque login/logout, IP, timestamp, user-agent, succès/échec
- [ ] Fichier `audit_log.rds` dans `config_files/` sur S3
- [ ] Vue dans le module `dev` et `super_admin`

### 4.2 Token de refresh séparé
- [ ] Deux tokens : `session_token` (courte durée) et `refresh_token` (longue durée)
- [ ] Le `refresh_token` renouvelle silencieusement le `session_token`

### 4.3 Sélection de langue ✅
- [x] `config_global$show_idioma` contrôle la visibilité du sélecteur
- [x] `config_global$supported_idiomas` (liste nommée)
- [x] `protegr2_lang_dropdown()` génère le dropdown dans tous les templates
- [x] Dropdown intégré dans les 6 templates
- [ ] Tester les 3 langues (fr, en, es) sur toutes les clés i18n

### 4.5 🟠 Logging structuré
- [ ] Remplacer les `print()` / `message()` par un système unifié (candidat : `logger`)
- [ ] Niveaux : INFO login/logout, WARN tentatives échouées, ERROR S3

---

## Infrastructure serveur

### IP client sur VPS sous-dossier (ex. avnumbers.ca/finance)
- [ ] Le nginx générique de `avnumbers.ca` n'a pas le bloc `location ~ ^/[^/]+/api/get-client-ip$`
- [ ] L'ajouter pour obtenir l'IP réelle
- [ ] Vérifier `proxy_set_header X-Real-IP $remote_addr;` dans les blocs proxy
- [ ] Tester avec le projet finance

---

## Phase 5 — Backend multi-mode : config_user + sessions postgres ✅

### Principe
Le code du package reste identique quel que soit le mode. Des fonctions internes
routent vers le bon backend selon `config_global$protegR2$user_config_backend`.
`users_auth.rds` reste **toujours sur S3**.

### Ce qui suit le backend configuré
- `config_user` — préférences par utilisateur, structurées par package
- Sessions (`session/{token}.rds`) — migrées vers `protegr2.sessions` en mode postgres

### Trois modes
- **Mode 1 `"none"`** : auth uniquement, tous identiques (sauf rôle protegR2)
- **Mode 2 `"s3"`** : sessions + `config_files/config_user/{username}.rds` sur S3
- **Mode 3 `"postgres"`** : sessions dans `protegr2.sessions`, `config_user` dans
  `protegr2.user_config` (JSONB) — latence ~1-5ms

### Structure de la DB postgres (schéma `protegr2`)
> Voir `inst/opencode/convention/postgres_conventions.md` pour le détail (incluant
> les tables de permissions `group_permissions` / `group_members`).

### Fonctions d'initialisation ✅
- `protegR2_init_users()` — crée `users_auth.rds` sur S3 (toujours)
- `protegR2_init_postgres(pool)` — crée schéma `protegr2` + tables + lignes par défaut
- `protegR2_setup(config_global, pool = NULL)` — orchestre les deux selon le backend

### Gestion des sessions multi-backend ✅
- `cookie_set_user()` / `cookie_auto_login()` / `cookie_validator_delete()` /
  `perform_logout()` / observe 45s / observe throttle — 3 backends (`R/model_session.R`)
- `protegR2_server(pool = NULL)` — pool dans `session$userData$pool`
- Testé sur finance ✅

### Fonctions d'accès config_user ✅
- `get_user_config()` / `set_user_config()` — 4 backends (`R/model_user_config.R`)
  incluant `"local"` (read-only, sessions en mémoire, `pkg_shiny_test` uniquement)

---

## Phase 6 — Système de permissions granulaires

> **Remplacée par `inst/opencode/roadmap.md`.** L'architecture décidée (tables
> `group_permissions` / `group_members`, catalogue par package, default-deny, groupes
> OU, overrides, blob `config_user`, UI admin par toggles) est entièrement décrite et
> planifiée dans le roadmap (phases A-D). Ne pas implémenter l'ancien système
> (`mbhlcore`, JSONB unique, `registries`) décrit dans les versions précédentes de
> ce fichier.

---

## Améliorations à réévaluer plus tard

Ces points sont valides techniquement mais non prioritaires pour l'usage actuel du package.

- **Expiration de session absolue** en plus de la glissante.
- **Notification de connexion** : alerter par email si un nouvel appareil est détecté.
- **Google Analytics** : `ga_id` dans `config_global`, injection GA4 dans `protegR2_ui()`.
  **Non testé de bout en bout** — à valider quand le besoin se présentera.
- **Messages et notifications entre utilisateurs** : icône + badge, panneaux déroulants,
  stockage S3.
- **Credentials DB** : migrer les credentials PostgreSQL de `config_global$protegR2$db`
  vers des variables d'environnement. Les credentials ne doivent jamais apparaître dans
  les fichiers sauvegardés sur S3 ou dans le code source.