# Instructions — Écrire un package de modules compatible protegR2

> **Public : IA (Claude).** Ce fichier est conçu pour être collé au début d'une
> session Claude travaillant sur un **package qui ne contient que des modules
> Shiny** destinés à être branchés dans une application qui utilise `protegR2`.
> Ton impératif, checklist actionnable. Lis tout avant d'écrire du code.

---

## 1. But et contrat

Tu écris un **package de modules Shiny** (un ou plusieurs). Tu n'écris **pas**
une application. L'application hôte (qui utilise `protegR2` + `bslib`) s'occupe
de :

- la page (`page_sidebar()`, `page_navbar()`, `page_sidebarHL()`, etc.) ;
- l'authentification, les cookies, les sessions, le thème, la langue ;
- **l'insertion** de chaque module dans son layout.

**Le module est agnostique au layout.** Tu ne sais pas — et tu n'as pas à savoir —
dans quel layout il finira. Tu ne dois donc **jamais** :

- définir une page (`page_*()`) ;
- créer un `bslibHL::hl_nav_panel()`, un `nav_panel()`, une `sidebar()` ou un
  onglet de navigation : c'est l'app hôte qui enveloppe ton module (typiquement
  dans son fichier `protegR2_load_modules_UIs.R`) ;
- appeler `protegR2_ui()` / `protegR2_server()` ;
- gérer le login, le logout, le thème ou le sélecteur de langue.

### Forme exigée de chaque module

Une paire standard, avec namespace :

```r
mod_<nom>_ui <- function(id) {
    ns <- shiny::NS(id)
    # RETOURNE DU CONTENU bslib BRUT — inséré tel quel dans le layout de l'hôte.
    # Pas de page, pas de nav_panel, pas de sidebar.
    bslib::layout_columns(
        bslib::card(
            bslib::card_header("Titre"),
            shiny::plotOutput(ns("plot"))
        )
    )
}

mod_<nom>_server <- function(id, ...) {
    shiny::moduleServer(id, function(input, output, session) {
        # logique
    })
}
```

La sortie de `mod_<nom>_ui()` doit être un **bloc bslib valide** (cards, inputs,
outputs, `layout_columns()`, …) insérable directement dans un conteneur de l'hôte.

---

## 2. Conversion shinydashboard → bslib (Bootstrap 3 → 5)

Si tu migres depuis `shinydashboard` / `protegR`, remplace les composants :

| shinydashboard | bslib |
|---|---|
| `box(...)` | `bslib::card()` + `card_header()` / `card_body()` |
| `valueBox()` / `infoBox()` | `bslib::value_box()` |
| `tabBox()` | `bslib::navset_card_tab()` |
| `fluidRow()` + `column()` | `bslib::layout_columns(col_widths = ...)` ou `layout_column_wrap()` |
| `box(width = n)` | géré par `layout_columns(col_widths = ...)`, pas sur la card |

- Retire `library(shinydashboard)` et tout import shinydashboard du `DESCRIPTION`
  et du `NAMESPACE`.
- Ajoute `bslib` aux dépendances (`Imports`).

---

## 3. Thème dark/light — AUCUNE couleur codée en dur

L'app hôte bascule entre les modes clair et sombre en changeant l'attribut
`data-bs-theme` sur `<html>` (Bootstrap 5.3 color modes). Le basculement est
instantané, côté client, sans rechargement CSS.

**Règle par défaut :** ton module ne doit contenir **aucune couleur en dur** pour
l'**esthétique générale** (ni en CSS, ni en style inline, ni dans des arguments
de couleur). Utilise **exclusivement** les variables CSS Bootstrap, qui se
réévaluent selon le mode :

- `var(--bs-body-bg)`, `var(--bs-body-color)`
- `var(--bs-primary)`, `var(--bs-secondary)`
- `var(--bs-border-color)`
- `var(--bs-secondary-bg)`, `var(--bs-tertiary-bg)`
- `var(--bs-emphasis-color)`, `var(--bs-heading-color)`

Si tu codes `#ffffff` ou `color: black`, le composant restera figé dans un seul
mode et cassera l'autre. Pour les graphiques (ggplot/plotly), évite de fixer des
fonds/textes en dur ou lis le mode courant si nécessaire.

**Exception — couleurs sémantiques.** Si la couleur porte un **sens** (pas juste
du décor), il est **correct** de la coder en dur : rouge = erreur/refus/suppression,
vert = succès/accord, noir = texte principal, etc. Le sens fonctionnel prime sur
la variabilité du thème. Règle de décision :
- **Esthétique générale** (fond, accent décoratif, arrière-plan) → thème / CSS / `var(--bs-*)`.
- **Sémantique** (état, statut, avertissement, validation) → peut être codée en dur.

---

## 4. Accès au contexte protegR2 (côté serveur du module)

protegR2 expose tout via `session$userData`. Depuis un `moduleServer`, le
`session` reçu donne accès à :

| Besoin | Accès |
|---|---|
| Langue active (reactiveVal) | `session$userData$idioma()` → `"fr"` / `"en"` / `"es"` |
| Config globale (lecture) | `session$userData$config_global` |
| Config utilisateur (perms + prefs) | `session$userData$config_user` |
| Hash bcrypt de l'utilisateur courant | `session$userData$user_info$valid_user()$hash_password` |
| Traductions | fonction `tr()` — si l'hôte la transmet au module, l'accepter en argument |

- **Ne duplique pas** le rôle dans le module. Les 4 rôles
  (`user`/`admin`/`super_admin`/`dev`) servent à protegR2 lui-même, pas à la
  logique métier d'un module. Pour décider ce qu'un utilisateur peut voir/faire,
  utilise le **système de permissions** (§5), pas le rôle.
- N'accède jamais à S3 ou à un pool directement pour l'auth : protegR2 gère ça.
  Pour les données métier, accède au stockage normalement (S3 via `s3db`).

### 4.1 Ré-authentification (mot de passe pour une action sensible)

Le hash bcrypt de l'utilisateur connecté est disponible dans
`session$userData$user_info$valid_user()$hash_password`. Il permet d'implémenter
une **re-demande du mot de passe** pour les actions sensibles (modifier des
données critiques, accéder à des infos confidentielles) sans dépendre de protegR2
ni faire d'appel réseau — `sodium` est une dépendance classique, pas protegR2 :

```r
# Dans un module (après avoir demandé le mot de passe dans un modal, ex. passwordInput)
hash  <- session$userData$user_info$valid_user()$hash_password
if (!sodium::password_verify(hash, input$reconfirm_password)) {
  # refuser : mot de passe incorrect
} else {
  # accorder : action sensible autorisée
}
```

> **Règle de sécurité** : le hash ne quitte **jamais** la session serveur. Ne le
> mets pas dans un cookie, un input UI, une URL, ni ne le log/`print()`. Il est
> en mémoire uniquement. Pour éviter le brute-force sur cette re-authentification,
> limite le nombre de tentatives (réutilise un compteur court, ou un
> `Sys.sleep()` avant de réautoriser).

### 4.2 Tester ton module en isolation (sans l'app hôte)

Pour **voir** ton module pendant le développement (UI, interactions) **sans
installer le package dans un projet** ni démarrer toute l'auth protegR2, on monte
une **mini-app Shiny de démonstration** dans ton propre package (ex.
`dev/run_mod_explor.R`), en **simulant le strict minimum de `session$userData`**
que le module consomme.

Le principe : protegR2 n'est **pas** nécessaire. Dans l'app hôte c'est
`protegR2_server()` qui peuple `session$userData` ; en test, tu le peux à la main.

| Besoin du module | Clé(s) à injecter dans `session$userData` |
|---|---|
| Config de ton package | `config_global$monpackage` |
| Accès S3 | `config_s3_location` (via `readRDS("inst/app/data/config_s3_location.rds")`) + `s3_connection_HL()` |
| Identité de l'utilisateur | `user_info$valid_user` (reactiveVal), `user_info$user_role` (reactiveVal) |
| Préférences / permissions | `config_user` (+ `config_global$protegR2$user_config_backend` et `user_info$valid_user` non-NULL) |
| Traduction | `tr <- function(x) x` (neutralisé) ou `utilsHL::make_tr(i18n = i18n_db, lang = reactiveVal("fr"))` |

```r
# dev/run_mod_explor.R — démo du module sans app hôte protegR2
library(shiny); library(bslib)
devtools::load_all()

userData <- list()
userData$config_global$monpackage$tzone <- "Canada/Eastern"  # ce que ton module lit
# ... injecter uniquement ce que le module consomme, rien de plus ...

ui <- bslib::page_fluid(
  theme = bslib::bs_theme(version = 5),
  mod_<nom>_ui("explor")
)
server <- function(input, output, session) {
  session$userData <- userData   # rôle de l'app hôte, joué à la main
  mod_<nom>_server("explor", session)
}
shinyApp(ui, server)
```

> **Règle générale** : n'injecter que le minimum. Chaque clé non simulée doit
> correspondre à une dépendance réelle du module ; inutile de reproduire tout
> `user_info`/`auth_status` si le module ne s'en sert pas. Le pattern détaillé
> vit dans `protegR2.md` §7 (conventions internes).

---

## 5. Système de permissions — le levier de contrôle d'accès

C'est ici que se joue « qui peut quoi ». Le système est volontairement
**flexible** et **propre à chaque package / module** : chaque package déclare ses
propres permissions, et elles peuvent différer d'un module à l'autre.

### 5.1 Déclarer le catalogue de permissions (responsabilité de TON package)

Ton package fournit un **catalogue** : la liste de toutes les permissions qu'il
offre, regroupées **par module**. C'est la source de vérité — l'UI admin
(du projet hôte) s'en sert pour générer les toggles, et protegR2 l'utilise pour
valider qu'une clé existe.

Le catalogue vit dans **`inst/data/permissions.rds`** de ton package (statique,
versionné avec le package) :

```r
# inst/data/permissions.rds
list(
    <module> = list(
        can_view   = "Voir le module",
        can_export = "Exporter les données",
        can_edit   = "Modifier les enregistrements"
    ),
    <autre_module> = list(
        can_approve = "Approuver"
    )
)
```

- La **clé** d'une permission est `"<monpackage>.<module>.<permission>"`
  (ex. `logpage.consultation.can_view`). C'est cette clé que protegR2 stocke
  dans les groupes et que tu utilises dans les helpers.
- La **valeur** (chaîne de description) sert à afficher un libellé lisible dans
  l'UI admin. Elle peut être une clé i18n si tu veux la traduire.
- `protegR2_permissions_init()` (appelé par l'app hôte au démarrage) lit les
  catalogues de tous les packages et les rend disponibles.

**Règle d'or : ajoute la permission au catalogue AVANT de l'utiliser dans le
code.** Une permission utilisée mais absente du catalogue est invisible pour
l'admin et restera donc à `NULL` (refus) pour tout le monde.

### 5.2 Vérifier une permission (dans le serveur du module)

Lis `config_user` une fois, puis teste avec les helpers protegR2 :

```r
config_user <- session$userData$config_user

# Gate d'affichage / de logique — TRUE si accordé, FALSE sinon (refus par défaut)
if (has_permission(config_user, "<monpackage>", "<module>", "can_export")) {
    # afficher le bouton export / activer la fonctionnalité
}

# Garde dure pour une action critique — lève une erreur si refusé
assert_permission(config_user, "<monpackage>", "<module>", "can_edit")
```

Signatures réelles (4 arguments, **sans `session`**) :

```r
has_permission(config_user, package, module, permission)      # -> TRUE / FALSE
assert_permission(config_user, package, module, permission)   # -> erreur si refusé
```

### 5.3 Sémantique — ce qui arrive à `config_user`

`config_user$<package>$<module>$<permission>` peut valoir `TRUE`, `FALSE` ou
`NULL` (clé absente). **En lecture, `NULL` = refus par défaut** — `isTRUE()`
(utilisé en interne) traite les trois cas correctement, tu n'as jamais à gérer
`NULL` toi-même.

Cependant, `config_user` **n'est pas simplement ce que l'admin a coché**. Il est
**construit** par protegR2 au login / refresh à partir de deux sources :

| Source | Rôle |
|---|---|
| **Groupes de permissions** | L'utilisateur appartient à des groupes (transverses aux packages). Un groupe accorde des clés `package.module.permission`. **OU** entre groupes : un seul accord suffit. |
| **Overrides individuels** | L'admin peut `TRUE` (accorder) ou `FALSE` (refuser) une permission **individuellement** à un utilisateur. L'override **domine** les groupes : `FALSE` individuel bloque même si un groupe accorde ; `TRUE`/absent laisse passer. |

Résultat en mémoire de session :

```
groupes de l'utilisateur (OU)  ──►  overrides individuels (TRUE/absent garde, FALSE retire)  ──►  config_user
```

**En lecture, tu ne distingues jamais « via groupe » vs « via override »** : tu
lis `config_user$<package>$<module>$<permission>` avec `has_permission()`.
La provenance est transparente pour ton module.

### 5.4 Ce qui n'est PAS ton affaire

- La **construction** de `config_user` (lecture des groupes + overrides,
  réduction OU) et la **découverte** des catalogues sont gérées par protegR2
  au login / refresh. Ton package ne touche **jamais** aux tables `group_*` —
  il se contente de **fournir son catalogue** et de **consommer** `config_user`.
- Le bypass éventuel du rôle `dev` est géré par protegR2, pas par toi.

---

## 6. Dépendances et nettoyage

### 6.1 Backend de stockage — choix d'infrastructure, pas du package de modules

L'app hôte choisit son backend dans `config_global$protegR2$user_config_backend`
(`"s3"` / `"postgres"` / `"local"` / `"none"`). Il détermine où vivent les
groupes, les membres et les overrides individuels.

**Ce choix n'affecte pas ton package de modules.** Tu reçois `config_user`
**déjà construit en mémoire** dans `session$userData$config_user` — la source
(S3 ou PostgreSQL) est transparente pour toi. Tu n'ouvres jamais de connexion DB
toi-même et tu n'introduis aucune dépendance `pool`/`DBI`/`RPostgres` à moins
que ton module ait lui-même besoin de lire des **données métier** dans PostgreSQL
(contexte spécifique au projet, distinct du système d'auth/permissions).

### 6.2 Nettoyage des dépendances

- Retire tout reliquat `shinydashboard` / `protegR` du `DESCRIPTION` et du
  `NAMESPACE`.
- Déclare en `Imports` : `shiny`, `bslib` (+ `protegR2` pour `has_permission`,
  `assert_permission` si tu les appelles).
- **Ne déclare pas** `get_user_config` : `config_user` est lu via
  `session$userData$config_user`, pas via une fonction importée.

---

## 7. Checklist finale avant de livrer

- [ ] Chaque module = `mod_<nom>_ui(id)` + `mod_<nom>_server(id, ...)`, avec `NS()`.
- [ ] L'UI retourne du **contenu bslib brut** — pas de `page_*()`, pas de
      `hl_nav_panel()`, pas de `sidebar()`.
- [ ] Composants shinydashboard convertis en bslib (table §2).
- [ ] **Aucune couleur en dur pour l'esthétique** — uniquement des `var(--bs-*)`.
      Couleurs sémantiques (rouge/vert/noir, etc.) autorisées si elles portent un sens.
- [ ] Langue / config lues via `session$userData$idioma()` /
      `session$userData$config_global` ; `config_user` via
      `session$userData$config_user` (jamais via une fonction importée).
- [ ] Toutes les permissions utilisées sont **déclarées dans le catalogue**
      `inst/data/permissions.rds` (structure `list(module = list(permission = "description"))`).
- [ ] Accès gardés par `has_permission()` / `assert_permission()` (refus par défaut).
- [ ] Aucune dépendance `pool`/`DBI`/`RPostgres` introduite pour l'auth — sauf si le module lit lui-même des données métier dans PostgreSQL (choix explicite du projet).
- [ ] `library(shinydashboard)` et imports associés supprimés.

---

## 8. Fichiers générés — ne jamais y toucher

Les fichiers `man/*.Rd` et `NAMESPACE` sont **générés par `roxygen2::document()`**.
Ne les édite **jamais** à la main, et **n'appelle jamais** `document()` ni
`check()` toi-même : l'utilisateur les lance lui-même. Toute incohérence sera de
toute façon écrasée par le prochain `document()`. Tu te limites à corriger le
code source R et les fichiers de conventions (`.md`).
