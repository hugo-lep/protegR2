# protegR2 — Référence interne de fonctionnement

> **Public visé : le développeur de `protegR2` et les agents de programmation qui
> travaillent sur le package.** Ce fichier documente le fonctionnement interne de
> protegR2 (état de session, configuration, setup du projet, async, pièges) pour
> ne pas devoir relire tout le code à chaque intervention.
>
> **Il n'est PAS destiné au package de modules consommateur** (ex. `logpage`,
> `mbhlcore`). Pour écrire un package de modules compatible, voir le contrat
> consommateur : `inst/files_to_copy/conventions/instruct_protegR2.md`.
>
> **Il n'est PAS non plus le guide du projet hôte** (l'app qui assemble protegR2
> + les modules) : voir les conventions dans `inst/files_to_copy/conventions/`.

> Sources de vérité dans le package protegR2 : `inst/opencode/plan.md` (plan de
> dev hors-permissions), `inst/opencode/roadmap.md` (architecture des permissions),
> `inst/files_to_copy/conventions/*.md`, et les templates `inst/files_to_copy/`.

---

## 1. Rôle et frontière des responsabilités

| Couche | Responsable | Où ça vit |
|---|---|---|
| Coquille (login, logout, session, cookie, thème, langue, layout) | **protegR2** | package, `R/*.R` |
| Contenu métier (les écrans de l'app) | **package partenaire** | modules Shiny, `R/mod_*.R` du projet |
| Fonctions de « câblage » (`protegR2_login_ui`, `protegR2_load_modules_UIs`, `protegR2_load_modules_servers`) | **le projet** (pas le package partenaire) | `R/` du projet, copiées par `protegR2_init_*()` |

Les modules du package partenaire sont appelés **depuis** les trois fonctions de
câblage listées ci-dessus. Le package partenaire n'a donc **pas besoin** d'importer
protegR2 pour son code métier ; il n'accède à protegR2 qu'à travers l'**état de
session** et les helpers décrits ci-dessous.

---

## 2. Dépendances communes (le « socle » maison)

Un projet consommant protegR2 s'appuie sur les packages maison suivants, installés
depuis GitHub via le champ `Remotes` de `DESCRIPTION` :

| Package | Rôle | Fonctions clés utilisées |
|---|---|---|
| `s3db` | Accès au stockage S3 (sessions, `users_auth`, `config_global`, `config_user`) | `s3_connection_HL()`, `s3readRDS_HL()`, `s3saveRDS_HL()`, `s3exist_HL()`, `s3delete_HL()`, `s3list_HL()`, `set_config_s3_location()`, `set_config_s3_access()` |
| `utilsHL` | Aide interne (i18n) | `make_tr()` |
| `bslibHL` | Layout sidebar multi-pages (style `sidebarHL` uniquement) | `page_sidebarHL()`, `page_sidebarHL_server()` |

Ces dépendances sont déjà déclarées par protegR2 ; le package partenaire n'a à les
déclarer que s'il les utilise **directement** dans son propre code (typiquement
`s3db` pour lire/écrire ses propres objets S3, ou `utilsHL::make_tr` pour l'i18n).

---

## 3. État de session partagé : `session$userData`

Tout l'état protégé est centralisé dans `session$userData`, accessible depuis les
modules **si** la session principale leur est passée en argument (patron standard
`mod_x_server(id, ..., main_session)`). C'est le **seul** canal de communication
entre le package partenaire et protegR2.

### 3.1 Clés principales

```r
session$userData$config_global        # liste chargée depuis S3 (voir §4)
session$userData$config_s3_location   # accès S3 du projet (voir encadré ci-dessous)
session$userData$pool                 # pool postgres (NULL si backend != "postgres")
session$userData$idioma               # reactiveVal(code langue), ex. "fr"
session$userData$theme_bs             # bs_theme() de la session (pour page_*(theme=))
session$userData$style                # "sidebar" | "navbar" | "fluid" | "fillable" | "fixed" | "sidebarHL"
session$userData$config_user          # blob des permissions (construit par protegR2, voir §4.2/4.3)
```

> **`config_s3_location` vs `config_user` — deux choses totalement distinctes.**
>
> - **`config_s3_location`** : l'**accès S3 du projet**. C'est le contenu du fichier
>   `config_s3_location.rds` (données cryptées) présent dans le projet, qui pointe
>   vers le bucket/dossier S3 du projet. Il est chargé dans `global.R` puis copié
>   dans `session$userData$config_s3_location`. Le projet le lit pour effectuer
>   ses **propres** opérations S3 (`s3readRDS_HL`, `s3saveRDS_HL`, …) dans son
>   dossier (ex. `monpackage/…`). C'est un concept **par projet**, statique.
>
> - **`config_user`** : le **blob des permissions de l'utilisateur connecté**
>   (voir §4.2). C'est un concept **par utilisateur**, **construit** par protegR2
>   au login / refresh (groupes OU + overrides), pas lu/écrit directement par le
>   projet. Rien à voir avec l'accès S3 du projet.

### 3.2 `user_info` — l'utilisateur connecté

> Le **détail complet** de `session$userData$user_info` (valid_user, token_value,
> user_auth, user_role, auth_status), du stockage des sessions et des deux tokens
> (`session$token` vs `token_value`) est documenté dans
> [`auth_session_flow.md`](auth_session_flow.md).
> Voir aussi §9 ci-dessous pour le fonctionnement de protegR2.

Accès courant (utile au dev) :

```r
role <- session$userData$user_info$user_role()
user <- session$userData$user_info$valid_user()   # liste : username, userID, role, ...
auth <- session$userData$user_info$user_auth()     # NULL = déconnecté | username
```

> `user_auth` (NULL/username) et `auth_status` (`checking`/`in`/`out`) sont deux
> choses distinctes. Pour décider si l'utilisateur est *réellement* connecté,
> tester `user_auth()` non-NULL ; `auth_status` sert au rendu de la bascule
> splash/login/app.

---

## 4. Configuration : `config_global` et `config_user`

### 4.1 `config_global` — structurée **par package**

`config_global` est **une seule liste** chargée depuis S3 (`config_files/config_global.rds`)
au démarrage de `global.R`, partagée entre toutes les sessions, puis copiée dans
`session$userData$config_global`. Elle est organisée par package pour éviter les
collisions de noms :

```r
config_global <- list(
  protegR2 = list(
    cookie_name       = "...",
    lang_choice       = TRUE,
    lang_default      = "fr",
    lang_options      = list(fr = list(mini_label = "FR", label = "Français"), ...),
    header_title      = "...",
    theme             = list(bootswatch = "darkly", primary = "#3c8dbc"),
    security          = list(token_check_interval_s = 45, cookie_throttle_ms = 240000,
                             max_login_attempts = 5, lockout_duration_s = 30),
    login             = list(background_img = "...", card_width_px = 420),
    user_config_backend = "none",   # "none" | "s3" | "postgres" (ou "local" en test)
    user_permissions    = FALSE,
    db                  = list(...)  # requis seulement si backend == "postgres"
  ),
  monpackage = list(   # ← le package partenaire ajoute SA sous-liste ici
    option = TRUE,
    ...
  )
)
```

**Convention pour le package partenaire** : il lit/écrit **uniquement** sa propre
sous-liste `config_global$monpackage`. Il ne doit **jamais** toucher à
`config_global$protegR2`.

### 4.2 `config_user` — préférences et permissions par utilisateur, **par package**

`config_user` est une liste **structurée par package** propre à **l'utilisateur
connecté**. Elle vit **en mémoire de session** dans `session$userData$config_user`
et est **construite par protegR2** (groupes + overrides, voir §4.3). C'est un
concept **par utilisateur**, distinct de `config_global` (par projet, §4.1) et de
`config_s3_location` (accès S3 du projet, §3.1).

**Deux choses coexistent dans `config_user` :**

1. **Les permissions** (le blob `config_user$<package>$<module>$<permission>`) —
   **construites** par protegR2 au login / refresh. C'est la partie qui décide
   « qui peut quoi ». Lire en mémoire, jamais écrite par le projet.
2. **Les préférences** (ex. `config_user$monpackage$watchlist`) — lues/écrites
   via `get_user_config()` / `set_user_config()` (fonctions exportées protegR2).

Structure attendue :

```r
list(
  protegr2   = list(dark_mode = "dark"),                        # réservé protegR2
  monpackage = list(
    theme     = "light",                                        # préférence
    watchlist = c("AAPL", "MSFT"),                              # préférence
    module    = list(can_edit = TRUE)                           # permission (construite)
  )
)
```

`get_user_config()` / `set_user_config()` branchant sur
`config_global$protegR2$user_config_backend` (`"none"` / `"local"` / `"s3"` /
`"postgres"`). Les **permissions**, elles, sont **construites** (pas lues
brutes) — elles ne passent pas par `get_user_config()`.

> **Règle clé** : le projet/package n'accède qu'à `config_user$monpackage`.
> `config_user$protegr2` est réservé à protegR2 (ex. `dark_mode`).

### 4.3 Permissions granulaires (optionnel)

Si `config_global$protegR2$user_permissions = TRUE`, protegR2 active le moteur de
permissions. `config_user` porte alors la structure imbriquée
`config_user$<package>$<module>$<permission>` et expose :

```r
has_permission(config_user, "monpackage", "module", "permission")   # TRUE/FALSE
assert_permission(config_user, "monpackage", "module", "permission") # stoppe si refusé
```

**Comment le blob est construit (au login et au refresh) :**

```
1. group_members (username)          → groupes de l'utilisateur (tables group_members)
2. group_permissions (groupes)       → accords (tables group_permissions) — un groupe
                                       peut accorder des clés de plusieurs packages
3. réduction OU                      → distinct sur (package, module, permission)
4. overrides individuels             → config_user$<package>$<module>$<permission>
                                       (TRUE/absent garde, FALSE retire)
5. → blob config_user$<package>$<module>$<permission> = TRUE/FALSE en mémoire
```

- **Groupes** : transverses aux packages, **OU** entre groupes (un accord suffit).
- **Override individuel** : domine les groupes — `FALSE` individuel bloque même si
  un groupe accorde ; `TRUE`/absent laisse passer.
- **Default-deny** : clé absente (ni groupe, ni override) = refus.
- **Catalogue** : chaque package fournit `inst/data/permissions.rds` (la liste de ses
  permissions par module). protegR2 le lit (`protegR2_permissions_init`) pour
  l'UI admin et valide qu'une clé écrite dans `group_permissions` existe.

**Construction** : `build_user_permissions()` (dans `service_permissions.R`) est
appelé au login manuel et à l'auto-login, après `check_host_access()`. Résultat
stocké dans `session$userData$config_user`.

**Lecture côté package consommateur — les deux fonctions exportées :**

```r
# TRUE si la permission est accordée, FALSE sinon (y compris clé absente = default-deny)
has_permission(config_user, "monpackage", "module", "permission")

# Comme has_permission(), mais stoppe (cli_abort) si la permission est refusée.
# À utiliser pour la sécurisation des actions critiques côté serveur.
assert_permission(config_user, "monpackage", "module", "permission")
```

La convention de lecture est toujours
`config_user$<package>$<module>$<permission>` : on lit le blob construit par
protegR2, on ne le reconstruit jamais soi-même.

> **Règle clé** : le package consommateur lit **uniquement**
> `config_user$<package>` (sa propre sous-liste du blob en mémoire de session).
> Il ne lit/écrit **jamais** directement les tables `group_permissions` /
> `group_members`, ni le catalogue. Ces tables sont gérées exclusivement par
> protegR2 (lecture à la construction, écriture via l'UI admin).

---

## 5. i18n : `i18n_db` et `tr()`

Le projet définit une variable `i18n_db` (dans `R/i18n_db.R`), une liste nommée de
clés → liste de traductions par code langue :

```r
i18n_db <- list(
  login    = list(fr = "Connexion",  en = "Login",  es = "Acceso"),
  logout   = list(fr = "Déconnexion", en = "Logout", es = "Cerrar sesión"),
  ma_cle   = list(fr = "…", en = "…", es = "…")
)
```

protegR2 construit `tr()` via `utilsHL::make_tr(i18n = i18n_db, lang = idioma)` et
le **passe aux fonctions de câblage** :

```r
protegR2_load_modules_UIs <- function(session, tr) { ... }
```

Le package partenaire reçoit donc `tr` en argument depuis le câblage (comme les
demos `mod_demo1_ui("demo1", tr)`). Il doit **ajouter ses clés à `i18n_db`** (pas
de table de traduction séparée), puis les utiliser via `tr("ma_cle")`.

> `tr()` est une closure qui relit `session$userData$idioma` à chaque appel → la
> langue suit automatiquement le sélecteur, sans reconfiguration.

---

## 6. Comment un module du package partenaire s'intègre

Le package partenaire expose des modules Shiny classiques (`mod_xxx_ui(id, ...)`,
`mod_xxx_server(id, ...)`). Ils sont branchés dans **deux** endroits, tous deux
dans le projet (pas dans le package) :

### 6.1 Dans `protegR2_load_modules_UIs(session, tr)`

Retourne la structure de navigation (un `nav_panel()` / `hl_nav_panel()` par écran),
avec **`value` stable** pour la restauration d'onglet via l'URL `?page=` :

```r
protegR2_load_modules_UIs <- function(session, tr) {
  nav_panel(
    title = tr("ma_page"),
    value = "ma_page",                    # stable, utilisé par ?page=
    mod_xxx_ui("xxx", tr)                 # module du package partenaire
  )
}
```

- Le **style** (`sidebar`, `navbar`, …) est décidé par le template choisi ; le
  module n'a pas à le connaître — il rend son contenu dans le `nav_panel`.
- Pour les layouts à navigation (`navbar`, `sidebarHL`), le composant racine doit
  porter `id = "nav_tab"` (contrat avec protegR2 pour la sauvegarde d'URL).

### 6.2 Dans `protegR2_load_modules_servers(sessions, input_main_app, main_session)`

```r
protegR2_load_modules_servers <- function(sessions, input_main_app, main_session) {
  mod_xxx_server("xxx", main_session = main_session)
}
```

Passe `main_session` à tes modules s'ils doivent lire `session$userData` (§3) ou
`get_user_config()`/`set_user_config()` (§4.2).

---

## 7. Tester un module sans app hôte (script de test interne)

Pour visualiser un module **sans installer le package dans un projet** ni lancer
l'app hôte protegR2, on écrit un script de test interactif **à l'intérieur du
package partenaire** (ex. `dev/run_mod_explor.R`), lancé depuis RStudio avec le
projet du package ouvert.

Le principe : protégerR2 n'est **pas** nécessaire. On simule le strict minimum de
l'état de session (`session$userData`) que le module consomme, puis on le monte dans
une petite app Shiny de démonstration.

### 7.1 Ce qu'il faut simuler — le contrat réel

Dans l'app hôte, c'est `protegR2_server()` qui peuple `session$userData` (§3). En
test, on reproduit **uniquement les clés dont le module a besoin** :

| Besoin du module | Clé(s) à injecter dans `userData` |
|---|---|
| Config du package partenaire | `config_global$monpackage` (et `config_global$protegR2` si le module lit des clés protegR2) |
| Accès S3 | `config_s3_location` (lu via `readRDS("inst/app/data/config_s3_location.rds")`) + `s3_connection_HL()` |
| Identité de l'utilisateur | `user_info$valid_user` (reactiveVal), `user_info$user_role` (reactiveVal) |
| Préférences utilisateur | fourni via `get_user_config(session)` → il faut `user_info$valid_user` **non-NULL** |
| Traduction | `tr` construit avec `utilsHL::make_tr()` (ou une fonction `tr <- function(x) x` pour neutraliser) |

`get_user_config()`/`set_user_config()` branchant sur
`session$userData$config_global$protegR2$user_config_backend` et
`session$userData$user_info$valid_user()` (§4.2), le script doit renseigner ces
deux éléments s'il veut tester la lecture/écriture de `config_user`.

### 7.2 Script minimaliste

```r
# dev/run_mod_explor.R — test interactif du module sans app hôte protegr2
library(shiny)
library(bslib)
library(s3db)
devtools::load_all()

# 1. Connexion S3 (accès aux données de vol, config, etc.)
s3_connection_HL()

# 2. Simuler session$userData — uniquement ce que le module consomme
userData <- list()
# Dans l'app hôte, config_s3_location est chargé par global.R puis copié dans
# session$userData. Ici, en test, on le lit directement depuis le fichier du projet.
userData$config_s3_location <- readRDS("inst/app/data/config_s3_location.rds")
userData$config_global$OTP$amR_auth    <- c("HUGO", "Lepage01")
userData$config_global$OTP$tzone       <- "Canada/Eastern"
userData$config_global$OTP$delay_limit <- 9

# 3. App de démonstration (bslib 5 requis pour var(--bs-*) et composants bslib)
ui <- bslib::page_fluid(
  theme = bslib::bs_theme(version = 5),
  bslib::card(
    bslib::card_header("Contrôles de test"),
    bslib::card_body(shiny::checkboxInput("dark_mode", "Mode sombre", value = FALSE))
  ),
  mod_explor_ui("explor")
)

server <- function(input, output, session) {
  session$userData <- userData          # rôle normalement joué par l'app hôte
  shiny::observe({
    session$setCurrentTheme(
      if (isTRUE(input$dark_mode)) bslib::bs_theme(version = 5, preset = "darkly")
      else                          bslib::bs_theme(version = 5)
    )
  })
  mod_explor_server("explor", session)
}

shinyApp(ui, server)
```

### 7.3 Variantes selon le besoin

- **Module qui appelle `get_user_config()`** — ajouter un utilisateur factice :
  ```r
  userData$config_global$protegR2$user_config_backend <- "none"  # ou "s3"/"postgres"
  userData$user_info$valid_user <- shiny::reactiveVal(list(username = "user1", userID = 1))
  ```
- **Module qui reçoit `tr`** — construire la traduction :
  ```r
  tr <- utilsHL::make_tr(i18n = i18n_db, lang = shiny::reactiveVal("fr"))
  # ou, pour un test rapide : tr <- function(x) x
  ```
- **Module qui lit `session$userData$user_role()`** — ajouter
  `userData$user_info$user_role <- shiny::reactiveVal("dev")`.

> Règle générale : n'injecter que le minimum. Chaque clé non simulée doit
> correspondre à une dépendance réelle du module ; inutile de reproduire tout
> `user_info`/`auth_status` si le module ne s'en sert pas.

---

## 8. Initialisation d'un projet (résumé)

1. `protegR2_init_project(background = TRUE, app = TRUE, R_files = TRUE)` — copie
   `global.R`, `server.R`, `ui.R`, `R/` de câblage, `www/`.
2. `protegR2_init_layout("fluid")` — copie le template de navigation voulu
   (`sidebar` | `navbar` | `fluid` | `fillable` | `fixed` | `sidebarHL`).
3. Configurer S3 : `set_config_s3_location()`, `set_config_s3_access()`,
   `s3_connection_HL()`.
4. Définir et enregistrer `config_global` (avec la sous-liste `$monpackage`).
5. `protegR2_setup(config_global, pool = NULL)` — crée `users_auth.rds` (toujours)
   et, si backend postgres, le schéma `protegr2` + tables.
6. Dans `server.R` : `protegR2_server(input, output, session, pool = pool)`.
   Dans `ui.R` : `protegR2_ui(config_global, idioma = TRUE)`.

Le template complet annoté : `inst/files_to_copy/dev/01_protegR2_start_{none,s3,postgres}.R`
(du package protegR2). Choisir le mode via `protegR2_init(mode = "none" | "s3" | "postgres")`,
qui copie le bon template sous le nom `inst/dev/01_protegR2_start.R`.

---

## 9. Opérations longues : `future` + `promises` (async)

Les apps protegR2 sont déployées sur un **VPS Linux + Shiny Server open-source**,
qui exécute **toutes les sessions d'une app dans un même processus R**. Conséquence
directe : une opération **bloquante** (lecture/écriture S3 lente, gros calcul, grosse
requête) fige **toute l'app pour tous les utilisateurs** connectés.

Pour éviter ça, rendre **asynchrone** toute opération risquant de bloquer les autres.

### 9.1 Quand rendre async

| Durée de l'opération | Stratégie |
|---|---|
| < ~1 s (petites lectures, calcul trivial) | **Synchrone** — l'overhead async coûterait plus cher que la tâche |
| > ~1-2 s (S3 volumineux, gros join, génération de fichier) | **Async** — via `future` + `promises` |

Ne pas async pour tout : réserver l'async aux opérations réellement longues.

### 9.2 Stack recommandée : `future` + `promises`

Deux packages, deux rôles distincts :

- **`future`** décide **où et comment** le code s'exécute. C'est lui qui fournit les
  « plans » via `plan()` : `multisession`, `multicore`, `sequential`, `cluster`, …
- **`promises`** gère le **résultat asynchrone** et son intégration dans Shiny
  (`%...>%`, `then()`). Il ne décide pas *où* le code tourne.

```r
# Dépendances (ajouter dans DESCRIPTION — Imports) :
#   future, promises

# Backend recommandé : multisession. Compatible Windows (dev) et Linux+Shiny
# Server (prod). À poser une fois, dans global.R du projet.
future::plan("multisession")

# Dans un module serveur, une opération longue devient non-bloquante :
output$resultat <- renderPlot({
  future::future({                                  # future : où (processus séparé)
    # code long / bloquant (ex. s3readRDS_HL d'un gros objet, calcul)
  }) %...>% {                                       # promises : quand c'est fini
    plot(.)
  }
})
```

Shiny reconnaît nativement les objets `promises` : le `render*()`/`reactive()`
reste en attente **sans geler** la session, et le résultat s'affiche quand il est prêt.

### 9.3 ⚠️ `multicore` interdit avec Shiny Server open-source

Toujours `plan("multisession")`, **jamais** `plan("multicore")` :

- `multicore` repose sur le **forking** du processus R : l'enfant hérite des
  ressources du parent, dont les **sockets WebSocket** des sessions. Avec Shiny
  Server open-source (mono-processus, sockets partagés), cela provoque des fuites
  de descripteurs, des connexions corrompues, voire des crashes.
- `multisession` lance un **processus R neuf et isolé** (PSOCK), sans hériter des
  sockets — sûr en contexte serveur multi-utilisateur.
- Sur Windows, `multicore` n'existe pas de toute façon ; `multisession` est le seul
  choix → **portable par défaut**.

### 9.4 Bonne pratique d'isolation (migration future)

Encapsuler l'exécution async derrière une petite fonction interne du package
plutôt que de saupoudrer `future::future()` partout :

```r
run_async <- function(expr) {
  future::future(expr)
}
```

Si un jour on migre vers une alternative (`mirai`/`crew`), seul le corps de
`run_async()` change — le code métier des modules reste intact.

### 9.5 Piège sécurité spécifique à protegR2

L'async ne doit **jamais** contourner la frontière d'authentification : ne rendre
l'app qu'une fois le token confirmé (état `auth_status`). Un `future` qui rendrait
du contenu protégé avant confirmation du login serait une régression de sécurité.

---

## 10. Pièges à ne pas régresser

- **Ne jamais** lire/écrire dans `config_global$protegR2` ni `config_user$protegr2`
  depuis le package partenaire — réservé à protegR2.
- **Ne jamais** `print()`/log de hash, token ou donnée sensible.
- Le fingerprint IP/User-Agent (`input$client_ip_data`) est **client-trusted** :
  ne pas l'utiliser pour des décisions de sécurité.
- Les bs_theme ne sont **pas sérialisables** (environnements R) : ils se définissent
  dans `global.R` (jamais sur S3). Sur S3 on stocke une spec `list(bootswatch=, primary=)`.
- `get_user_config()`/`set_user_config()` ne fonctionnent que si l'utilisateur est
  connecté (`valid_user()` non-NULL) et que le backend le permet (§4.2). Ils ne
  servent qu'aux **préférences** ; les **permissions** sont **construites** par
  `build_user_permissions()` et stockées dans `session$userData$config_user` (§4.3).
- Le blob `config_user` (permissions) est **reconstruit à chaque login et refresh**
  (jamais caché en session entre deux connexions).
- Les fonctions de câblage (`protegR2_load_modules_*`) sont capturées par protegR2
  via `sys.frames()` **uniquement au démarrage** (contexte non-réactif).