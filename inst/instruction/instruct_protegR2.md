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

**Conséquence absolue :** ton module ne doit contenir **aucune couleur en dur**
(ni en CSS, ni en style inline, ni dans des arguments de couleur). Utilise
**exclusivement** les variables CSS Bootstrap, qui se réévaluent selon le mode :

- `var(--bs-body-bg)`, `var(--bs-body-color)`
- `var(--bs-primary)`, `var(--bs-secondary)`
- `var(--bs-border-color)`
- `var(--bs-secondary-bg)`, `var(--bs-tertiary-bg)`
- `var(--bs-emphasis-color)`, `var(--bs-heading-color)`

Si tu codes `#ffffff` ou `color: black`, le composant restera figé dans un seul
mode et cassera l'autre. Pour les graphiques (ggplot/plotly), évite de fixer des
fonds/textes en dur ou lis le mode courant si nécessaire.

---

## 4. Accès au contexte protegR2 (côté serveur du module)

protegR2 expose tout via `session$userData`. Depuis un `moduleServer`, le
`session` reçu donne accès à :

| Besoin | Accès |
|---|---|
| Langue active (reactiveVal) | `session$userData$idioma()` → `"fr"` / `"en"` / `"es"` |
| Config globale (lecture) | `session$userData$config_global` |
| Config utilisateur (perms + prefs) | `get_user_config(session)` |
| Traductions | fonction `tr()` — si l'hôte la transmet au module, l'accepter en argument |

- **Ne duplique pas** le rôle dans le module. Les 4 rôles
  (`user`/`admin`/`super_admin`/`dev`) servent à protegR2 lui-même, pas à la
  logique métier d'un module. Pour décider ce qu'un utilisateur peut voir/faire,
  utilise le **système de permissions** (§5), pas le rôle.
- N'accède jamais à S3 ou à un pool directement pour l'auth : protegR2 gère ça.
  Pour les données métier, accède au stockage normalement (S3 via `s3db`).

---

## 5. Système de permissions — le levier de contrôle d'accès

C'est ici que se joue « qui peut quoi ». Le système est volontairement
**flexible** et **propre à chaque package / module** : chaque package déclare ses
propres permissions, et elles peuvent différer d'un module à l'autre.

### 5.1 Déclarer un registre de permissions (responsabilité de TON package)

Ton package **exporte une liste nommée** décrivant toutes ses permissions. C'est
la source de vérité et elle sert à générer dynamiquement les toggles de l'UI
admin côté hôte.

```r
#' @export
<monpackage>_permissions <- list(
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

**Règle d'or : ajoute la permission au registre AVANT de l'utiliser dans le
code.** Une permission utilisée mais absente du registre est invisible pour
l'admin et restera donc à `NULL` (refus) pour tout le monde.

### 5.2 Vérifier une permission (dans le serveur du module)

Lis `config_user` une fois, puis teste avec les helpers protegR2 :

```r
config_user <- get_user_config(session)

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

### 5.3 Sémantique des trois états

`config_user$<package>$<module>$<permission>` peut valoir :

| Valeur | Sens | `has_permission()` |
|---|---|---|
| `TRUE`  | accordé par l'admin | `TRUE` |
| `FALSE` | refusé explicitement | `FALSE` |
| `NULL`  | jamais configuré (clé absente) | `FALSE` |

`isTRUE()` (utilisé en interne) traite les trois cas correctement : **refus par
défaut**. Tu n'as donc jamais à gérer `NULL` toi-même.

### 5.4 Ce qui n'est PAS ton affaire

- L'**injection** des registres au démarrage et la **construction** de
  `config_user` (depuis PostgreSQL/S3) sont gérées par l'app hôte dans son
  `global.R`. Ton package se contente d'**exporter son registre** et de
  **consommer** `config_user` via les helpers ci-dessus.
- Le bypass éventuel du rôle `dev` est géré par protegR2, pas par toi.

---

## 6. Dépendances et nettoyage

### 6.1 Backend de stockage — choix d'infrastructure, pas du package de modules

L'app hôte choisit son backend dans `config_global$protegR2$user_config_backend` :

| Valeur | Description |
|---|---|
| `"s3"`      | Config utilisateur + permissions stockées sur AWS S3 (fichiers RDS par user) |
| `"postgres"`| Config utilisateur + permissions stockées dans PostgreSQL (plus rapide, recommandé pour les apps fréquentées) |
| `"none"`    | Pas de config par utilisateur (tous les users ont le même accès) |

**Ce choix n'affecte pas ton package de modules.** Tu reçois `config_user`
déjà construit en mémoire via `get_user_config(session)` — la source
(S3 ou PostgreSQL) est transparente pour toi. Tu n'ouvres jamais de connexion DB
toi-même et tu n'introduis aucune dépendance `pool`/`DBI`/`RPostgres` à moins
que ton module ait lui-même besoin de lire des **données métier** dans PostgreSQL
(contexte spécifique au projet, distinct du système d'auth/permissions).

### 6.2 Nettoyage des dépendances

- Retire tout reliquat `shinydashboard` / `protegR` du `DESCRIPTION` et du
  `NAMESPACE`.
- Déclare en `Imports` : `shiny`, `bslib` (+ `protegR2` pour `has_permission`,
  `assert_permission`, `get_user_config` si tu les appelles).

---

## 7. Checklist finale avant de livrer

- [ ] Chaque module = `mod_<nom>_ui(id)` + `mod_<nom>_server(id, ...)`, avec `NS()`.
- [ ] L'UI retourne du **contenu bslib brut** — pas de `page_*()`, pas de
      `hl_nav_panel()`, pas de `sidebar()`.
- [ ] Composants shinydashboard convertis en bslib (table §2).
- [ ] **Zéro couleur en dur** — uniquement des `var(--bs-*)`.
- [ ] Langue / config lues via `session$userData$idioma()` /
      `session$userData$config_global` ; `config_user` via `get_user_config(session)`.
- [ ] Toutes les permissions utilisées sont **déclarées dans le registre exporté**
      `<monpackage>_permissions`.
- [ ] Accès gardés par `has_permission()` / `assert_permission()` (refus par défaut).
- [ ] Aucune dépendance `pool`/`DBI`/`RPostgres` introduite pour l'auth — sauf si le module lit lui-même des données métier dans PostgreSQL (choix explicite du projet).
- [ ] `library(shinydashboard)` et imports associés supprimés.
