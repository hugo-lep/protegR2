# Roadmap — Système de permissions générique (protegR2)

> **Contexte (rédigé avec Hugo, déc. 2026)** : protegR2 fournit une coquille
> d'auth Shiny (bslib). On veut un système de **permissions granulaires par
> package/module** : chaque package consommateur (ex. `logpage`) déclare les
> permissions qu'il offre, et `protegR2` fournit le moteur générique de
> construction, de validation et d'administration — **sans rien hardcoder** lié
> à un package précis (`mbhlcore`, `logpage`, …).
>
> Objectif final : structurer `logpage` pour qu'il déclare ses permissions et
> lise ses accès via `has_permission()` / `config_user`, sans couplage à
> protegR2 autre que l'état de session.
>
> **Source de vérité de l'architecture décidée** : la discussion est consignée
> dans ce fichier (section « Architecture décidée »). C'est le contrat à
> respecter par toutes les étapes.

---

## Architecture décidée (contrat)

### Sémantique des permissions

- **Default-deny** : si aucune permission (ni groupe, ni individuelle) n'accorde
  l'accès, l'accès est refusé.
- **Groupes** : transverses aux packages (un groupe peut donner des accès à des
  outils de plusieurs packages). **OU** entre groupes : un seul accord suffit,
  les doublons sont sans effet.
- **Override individuel** : domine les groupes. `TRUE`/absent → laisse passer
  l'accord du groupe ; `FALSE` → bloque.
- Chaque utilisateur a au minimum sa page de config personnelle (accès de
  vérification toujours disponible).

### Structure de données (application — transverse, backend-dépendant)

| Donnée | Emplacement | Type |
|---|---|---|
| **Catalogue** `package → module → permissions` | `inst/data/permissions.rds` (dans chaque package consommateur) | **Statique**, versionné avec le package |
| Table **`group_permissions`** | `group_name, package, module, permission` | Dynamique, backend-dépendant |
| Table **`group_members`** | `group_name, username` | Dynamique, backend-dépendant |
| **Overrides individuels** | `config_user$<package>$<module>$<permission>` (TRUE/FALSE) | Dynamique, backend-dépendant |
| **Blob construit** | `session$userData$config_user` (mémoire) | Reconstruit à chaque login/refresh |

- Les deux tables (`group_permissions`, `group_members`) et les overrides vivent
  dans **l'application/projet** (transverse aux packages). Elles suivent le
  backend configuré (`s3` / `postgres` / `local`).
- Le **code** de création/édition/lecture de ces tables vit dans **`protegR2`**
  (générique), pas dans les packages consommateurs.
- Les packages consommateurs ne touchent **jamais** aux tables : ils lisent le
  blob `config_user` construit par `protegR2`.

> **Distinction clé** : les tables (postgres) sont le **stockage** (les accords
> configurés, par groupe et individuel). `config_user` est le **produit fini**
> calculé au login : une **liste de listes**
> `config_user$<package>$<module>$<permission>` (TRUE/FALSE). Les modules ne
> lisent que `config_user` (jamais la DB), via `has_permission()`.

### Flux de construction (`build_user_permissions`)

```
1. group_members (username)          → groupes de l'utilisateur
2. group_permissions (groupes)       → accords (avec doublons possibles entre groupes)
3. réduction OU                     → distinct sur (package, module, permission)
4. appliquer overrides individuels  → TRUE/absent garde, FALSE retire
5. → blob aplati config_user$<package>$<module>$<permission> = TRUE/FALSE
   stocké en mémoire de session
```

### API cible (fonctions protegR2 exportées)

- `protegR2_permissions_init(...)` — découverte + enregistrement des catalogues
  des packages consommateurs au démarrage (et disponibilité pour l'UI admin).
- `build_user_permissions(session)` — construit le blob au login/refresh.
- `has_permission(package, module, permission)` — TRUE/FALSE.
- `assert_permission(package, module, permission)` — stoppe si refus.
- **Auto-détection du blob** : `has_permission()` / `assert_permission()`
  retrouvent `session$userData$config_user` via `shiny::getDefaultReactiveDomain()`
  — pas besoin de passer `config_user` en argument en contexte réactif.
  Un paramètre `config_user` optionnel reste disponible (tests / hors contexte
  réactif, ex. `global.R`). Unique source de vérité : `session$userData$config_user`.
- Validation : toute clé `package.module.permission` écrite dans
  `group_permissions` doit exister dans le catalogue du package concerné
  (vérifiée par `protegR2`, qui lit les catalogues).
- UI admin : toggles **générés depuis le catalogue** (jamais de clé tapée à la
  main).

### Rôle vs permission (visibilité)

- **Rôle** (>= admin, dev) → gère les **sous-sections de la configuration** et
  les **outils système** (page dev). Un `super_admin` ne voit pas la page dev,
  même avec délégation totale.
- **Permission** (`has_permission`) → gère la **visibilité des pages métier**
  (modules applicatifs des packages enfants). C'est le mécanisme principal pour
  presque tout le reste du UI.
- **Construction du menu par permission** : trois fonctions **de protegR2**
  (l'ancienne version shinydashboard `add_mod` est **à réécrire** — aucune version
  moderne n'existe) construisent le menu latéral du projet en filtrant chaque
  page par `has_permission()`. Chaque fonction accepte une permission optionnelle
  (clé `package.module.permission`) ; `permission = NULL` = toujours visible ;
  `has_permission()` retrouve `config_user` seul (auto-détection via session).

  - **`add_mod_ui(ui, title, value, icon, package, module, permission)`** — une
    **page simple** (bouton → page). Retourne `nav_panel(...)` ou `NULL`.
  - **`add_mod_ui_sub(ui, title, value, icon, package, module, permission)`** — un
    **sous-item**, à placer dans un `add_mod`. Même logique de permission.
  - **`add_mod(title, icon, ...)`** — un **conteneur déroulant** de sous-pages. Il
    reçoit des `add_mod_ui_sub(...)` (certains `NULL`), **filtre les `NULL`**
    (permissions refusées), puis :
    - **0** sous-item accessible → `NULL` (le bouton du conteneur ne s'affiche pas —
      inutile de montrer un conteneur sans aucune page).
    - **≥ 1** sous-item accessible → `nav_menu(title, icon, ...)` **toujours**
      (pas de mécanisme de "drop" à 1 seul item). Le bouton du conteneur porte une
      information sémantique (ex. "Opération" ▸ "check_map"), conservée même quand
      un seul sous-item est accessible.

### Attribution des permissions (qui peut distribuer)

**Accès au module de permissions :** par **rôle** seul (**>= admin**). Pas de
permission système requise — un `admin` doit pouvoir créer un utilisateur ET lui
attribuer les accès aux pages dont il a besoin (créer un utilisateur sans pouvoir
lui donner d'accès serait inutile). (`user` n'y a jamais accès.)

**Découverte des packages à permissions :**
- protegR2 ne connaît pas à l'avance quels packages offrent des permissions.
- `config_global$protegR2$permissions <- c("logpage", "pubR", "OTP")` liste les
  packages concernés.
- Chaque package concerné fournit un **catalogue statique** `inst/data/permissions.rds`
  (au minimum un `can_view` par UI). protegR2 a son propre petit catalogue.

**Menu déroulant du module de permissions :**
- Liste les packages de `config_global$protegR2$permissions`.
- **Filtré par rôle** : un `admin` ne voit que les packages où il a au moins une
  permission (sinon le package est omis pour lui). super_admin / dev voient tous
  les packages.

**Section « Groupes » dans le module :** pour créer / modifier / supprimer des
groupes d'utilisateurs (tables `group_permissions` / `group_members`).

**Cibles d'attribution :**
- Utilisateurs de rôles `user` et `admin` (super_admin / dev ne sont **pas** des
  cibles — ils s'auto-attribuent en tout temps).
- **Groupes** d'utilisateurs.

**Catalogue utilisé pour attribuer (le contenu des toggles) :**
- `dev` → **catalogue statique** complet des packages.
- `super_admin` (utilisateur) → **catalogue statique** complet des packages
  (il voit et gère toutes les permissions, donc ne peut pas se "piéger" en se
  retirant un accès : il peut toujours le ré-attribuer).
- `admin` → **catalogue dynamique** : uniquement les permissions où il a lui-même
  `TRUE` dans ce package (règle d'héritage par délégation, au clé près — option (a)).

**Groupe « super-admin » (distinct de l'utilisateur super_admin) :**
- C'est un **groupe** d'utilisateurs géré **uniquement par le `dev`** (à
  l'interface, pas en codant). Le `dev` y accorde les permissions des super_admin
  (normalement presque tout, sauf cas particuliers : accès pas tout à fait prêt,
  ou permissions d'un package dont les UI ne sont pas intégrées à l'app — sans
  effet, mais potentiellement confusionnantes).
- L'utilisateur de rôle `super_admin` ne voit **pas** ce groupe, encore moins ne le
  modifie. Seul le `dev` le gère.
- Le super_admin voit en permanence ce qui est accordé au groupe super-admin → s'il
  s'enlève une permission (elle était dans le groupe), il la voit toujours et peut
  la ré-activer.

**Escalade (conséquence assumée) :** si un `admin` accorde une permission à un autre
`admin`, ce dernier l'ajoute à ses `TRUE` → il peut désormais **la redistribuer** à son
tour. C'est une propagation transitive de la délégation. Acceptée pour débuter, à
revoir plus tard si besoin (ex. limiter la redistribution).

### Intégration dans le flux d'auth

- Appeler `build_user_permissions()` après `check_host_access()`, **aux deux
  endroits** (login manuel + auto-login dans `server_auto_login`).
- Stocker le résultat dans `session$userData$config_user`.
- Accessible depuis tous les modules via `session$userData$config_user`.

### Point d'activation

- Flag `config_global$protegR2$user_permissions` (TRUE/FALSE). Si `FALSE`
  (défaut) : pas de build, `has_permission()` pas utilisé, aucune table créée.
- **Backend `local`** : mode test/demo read-only, **ni permissions ni préférences**
  persistées. Si `user_permissions = TRUE` en local (ex. `pkg_shiny_test`), le build
  tourne en mémoire (groupes + OU, sans overrides) mais **rien n'est écrit** sur
  disque. En prod, `local` n'est pas un mode exploitable.

---

## PHASE B — Implémentation du moteur générique de permissions

> Objectif : coder le moteur dans `protegR2` (générique), sans référence à un
> package consommateur. Ordre : fondation (données) → moteur → API → intégration
> → fonctions de construction UI → module d'administration → init projet.
>
> **Priorité de validation (déc. 2026)** : le moteur est d'abord validé sur le
> **backend `postgres`** (testé avec le package maison `logpage`), mais sans
> régresser les versions **`s3`** et **`local`** — les trois doivent rester
> fonctionnels (les tests unitaires couvrent les 3 backends mockés).
>
> **Rythme d'exécution (validé déc. 2026)** : chaque étape est traitée **dans l'ordre
> du roadmap**, et se **termine par une vérification manuelle** avant de passer à la
> suivante. Le but est de **ne jamais accumuler plusieurs étapes puis devoir revenir
> en arrière** — à chaque étape, on confirme que ce qui vient d'être fait fonctionne.
>
> **Deux niveaux de vérification (distincts)** :
> 1. **En cours de phase** : vérification **manuelle** à chaque étape (pas de
>    testthat). Elle doit juste prouver que l'étape fonctionne — ex. après la
>    création d'une table postgres, on fournit le **code SQL/R** pour vérifier que
>    la table existe avec les bonnes colonnes et contraintes. Pas besoin d'écrire des
>    tests unitaires à ce stade.
> 2. **En fin de phase** : les tests **testthat** sont écrits une seule fois, quand
>    le **concept est validé** (étape 10 pour la Phase B). Pendant la phase, écrire
>    des tests reviendrait à les maintenir à chaque itération alors que le concept
>    n'est pas encore stabilisé → perte de temps. Le testthat ne sert pas à valider
>    des créations de structure, mais la **logique** (fusion OU, overrides, API, etc.).
>
> **Note sur les tests existants** : `test-service_permissions.R` teste l'**ancienne**
> signature `mbhlcore` — il cassera dès l'étape 2 (réécriture du moteur). On ne le
> réécrit **pas** au fil de l'eau : on le met de côté (ou on l'adapte minimalement)
> et on le ré-écrit proprement à l'étape 10, quand le nouveau modèle est stable.

### B1. Fondation — accès aux données de permissions

**Étape 1 — Créer les fonctions d'accès aux tables `group_*` (génériques).**
- [ ] `group_permissions` : lecture (par groupe, par user), écriture, suppression.
- [ ] `group_members` : ajouter/retirer un membre, lister les groupes d'un user.
- [ ] Brancher sur le backend (`s3` / `postgres` / `local` / `none`).

### B2. Le moteur

**Étape 2 — Réécrire `build_user_permissions()` pour le modèle générique.**
- [ ] Signature : `build_user_permissions(session)` (lit l'utilisateur, le backend
      et les catalogues depuis `session$userData`).
- [ ] **Le fichier actuel `service_permissions.R` peut servir d'inspiration** : il
      implémente déjà la réduction OU (`BOOL_OR`), la structure imbriquée
      `config_user$<pkg>$<mod>$<perm>` et le helper `.insert_permission()` (clé
      plate → structure). C'est l'**ancien modèle `mbhlcore`** (lié à `personnel_id`
      et aux tables `mbhlcore.personnel_permission_groups`) — à **réécrire** pour le
      modèle générique, mais on conserve la logique de fusion et les tests de
      `has_permission`/`assert_permission`/`.insert_permission` qui sont déjà
      backends-agnostiques.
- [ ] Flux : `group_members(username)` → `group_permissions` (groupes) → réduction
      OU → overrides depuis `get_user_config()` → blob aplati.
- [ ] Stocker le résultat dans `session$userData$config_user`.
- [ ] Supprimer toute référence à `mbhlcore` / `personnel_id` / `protegr2_user_id`.
- [ ] Brancher selon `config_global$protegR2$user_config_backend`.
- [ ] **Renommer le fichier** `service_permissions.R` si l'architecture est validée
      (le nom reflète un moteur désormais générique, plus lié à un package).

**Étape 3 — Implémenter la découverte + validation des catalogues.**
- [ ] `protegR2_permissions_init(...)` : enregistre les catalogues des packages
      consommateurs (depuis leur `inst/data/permissions.rds`), y compris le petit
      catalogue de protegR2.
- [ ] Validation : une clé `package.module.permission` écrite dans
      `group_permissions` doit exister dans le catalogue du package concerné.
- [ ] Appeler cette validation à chaque écriture dans `group_permissions`.

### B3. API publique

**Étape 4 — Exposer l'API publique de permissions.**
- [ ] `has_permission(package, module, permission)` — TRUE/FALSE, retrouve
      `config_user` automatiquement via `getDefaultReactiveDomain()` (paramètre
      `config_user` optionnel pour tests / hors réactif).
- [ ] `assert_permission(package, module, permission)` — stoppe si refus.
- [ ] Exporter : `has_permission`, `assert_permission`, `build_user_permissions`,
      `protegR2_permissions_init` (+ helpers de tables internes).
- [ ] Vérifier la cohérence des signatures (tout est neuf, aucun appelant existant).

### B4. Intégration dans le flux d'auth

**Étape 5 — Brancher le build au login manuel et à l'auto-login.**
- [ ] Dans `100_server_blocks.R`, après `check_host_access()`, appeler
      `build_user_permissions()` et stocker dans `session$userData$config_user`.
- [ ] Le faire **aux deux endroits** (login manuel + `server_auto_login`).
- [ ] Respecter le flag `user_permissions` : si `FALSE`, ne rien construire.

**Étape 6 — Mettre à jour `get_user_config()` / `set_user_config()` si besoin.**
- [ ] Vérifier que les overrides individuels vivent bien dans `config_user` et
      sont lus par `build_user_permissions()`.
- [ ] S'assurer que `config_user$<package>$<module>$<permission>` est cohérent
      entre le build, `has_permission()` et les modules.
- [ ] **Cohabitation overrides / préférences — décision validée (déc. 2026)** :
      on **garde la structure plate** `config_user$<package>$<module>$<permission>`
      (pas de sous-espace `config_user$protegr2_permissions`). Préférences
      (ex. `dark_mode`) et overrides de permission (ex. `can_view = FALSE`) vivent
      côte à côte — ce sont dans les deux cas des variables qui modifient le UI,
      et `dark_mode` vit déjà dans `config_user$protegr2$dark_mode`.
      Pour éviter la **course à l'écriture** (un module qui écrit son package en
      écrasant les décisions d'admin), deux règles :
      1. **L'override est persistant dans le backend** (table/file), pas seulement
         en mémoire — c'est la source de vérité.
      2. **`build_user_permissions()` reconstruit le blob à chaque login/refresh**
         (jamais d'écrasement des préférences non-permission : il ne reconstruit
         que la partie `$package$module$permission` correspondant au catalogue,
         et ne touche pas `dark_mode` etc.).
      → Toute corruption accidentelle en mémoire est **temporaire** et **auto-réparée**
      au prochain build. Un module ne doit jamais écrire le blob entier sans d'abord
      relire (`cfg <- get_user_config(session)` puis modifier sa clé puis
      `set_user_config(cfg, session)`).
- [ ] **Comportement backend `local` — décision validée (déc. 2026)** : en `local`
      il n'y a **ni permissions ni préférences** — c'est un mode de test/demo
      read-only (on ne l'exploite pas en prod sur un VPS). Donc
      `get_user_config()` y retourne `NULL` (déjà le cas) et `build_user_permissions()`
      doit **tolérer ce `NULL`** : en local → groupes + réduction OU uniquement, **pas
      d'overrides** (aucun à lire). Pas de crash ni d'écriture locale.

### B5. Fonctions de construction du menu (par permission)

**Étape 7 — Créer `add_mod_ui`, `add_mod_ui_sub`, `add_mod`.**
- [ ] `add_mod_ui(ui, title, value, icon, package, module, permission)` — page
      simple → `nav_panel()` ou `NULL`.
- [ ] `add_mod_ui_sub(ui, title, value, icon, package, module, permission)` —
      sous-item, même logique.
- [ ] `add_mod(title, icon, ...)` — conteneur déroulant : filtre les `NULL`,
      **0** sous-item → `NULL`, **≥ 1** → `nav_menu()` (toujours, pas de "drop").
- [ ] `permission = NULL` = toujours visible ; `has_permission()` retrouve
      `config_user` seul.
- [ ] **Inspiration** : l'ancienne version shinydashboard `inst/temp_R_files/add_mod.R`
      (avec `add_mod_ui` / `add_mod_ui_sub`) a été **conservée** à cet effet
      (uniquement comme référence, à ne pas réutiliser tel quel — bslib, pas
      shinydashboard). **Note** : ne pas investir davantage dans ce fichier avant
      cette étape — s'il n'est pas là / exploitable quand on y sera rendu, on le
      ré-écrira de zéro (bslib).

### B6. Module d'administration des permissions

**Étape 8 — Créer le module d'administration des permissions.**
- [ ] **Accès au module par rôle seul (>= admin)** — pas de permission système.
- [ ] **Découverte des packages** : liste `config_global$protegR2$permissions`,
      menu déroulant. Filtré par rôle : un `admin` ne voit que les packages où il
      a au moins une permission ; dev / super_admin voient tout.
- [ ] **Section « Groupes »** : créer / modifier / supprimer des groupes
      d'utilisateurs (tables `group_*`), gérer les membres.
- [ ] **Attribution par utilisateur et par groupe** (cibles : rôles `user` et
      `admin`).
- [ ] **Catalogue des toggles** : dev / super_admin → catalogue **statique**
      complet ; admin → catalogue **dynamique** (ses propres `TRUE`).
- [ ] **Groupe « super-admin »** : géré uniquement par le `dev`, invisible pour le
      super_admin.
- [ ] Toggles **générés depuis le catalogue** (jamais de clé tapée à la main).
- [ ] Intégrer dans le menu de config admin (sous-menu « config »).

### B7. Initialisation du projet

**Étape 9 — Créer les tables de permissions + groupes par défaut à l'init.**
- [ ] Ajouter à `protegR2_setup()` / `protegR2_init_postgres()` la création des
      tables `group_permissions` / `group_members`.
- [ ] Créer le groupe « super-admin » et y ajouter l'utilisateur « super-admin »
      (membre initial unique) à l'initialisation d'un projet.
- [ ] Ajouter `config_global$protegR2$permissions` à l'init / template
      `01_protegR2_start.R`.

### B8. Tests

**Étape 10 — Tests unitaires du moteur (en fin de Phase B, concept validé).**
- [ ] Ré-écrire `test-service_permissions.R` pour le **nouveau** modèle (il teste
      encore l'ancienne signature `mbhlcore`) — c'est ici qu'on le refait proprement,
      pas au fil de l'eau.
- [ ] `build_user_permissions` : réduction OU, override individuel, default-deny,
      3 backends (mock S3/postgres/local).
- [ ] Validation des catalogues (clé existante / inexistante).
- [ ] `has_permission` (auto-détection + paramètre optionnel) / `assert_permission`.
- [ ] `add_mod_ui` / `add_mod_ui_sub` / `add_mod` (0 / 1 / ≥ 2 sous-items).

---

## PHASE C — Validation avec le package `logpage`

> Objectif : prouver que le moteur est générique en l'utilisant sur `logpage`,
> sans rien hardcoder dans `protegR2`.

**Étape 11 — Préparer `logpage` (catalogue).**
- [ ] Créer `inst/data/permissions.rds` dans `logpage` : hiérarchie des modules du
      package et leurs permissions.
- [ ] Ajouter les clés i18n nécessaires (pages de config, permissions).
- [ ] Ajouter `logpage` à `config_global$protegR2$permissions`.

**Étape 12 — Brancher `logpage` sur le moteur.**
- [ ] Appeler `protegR2_permissions_init(...)` avec le catalogue de `logpage`
      dans le `global.R` du projet de test.
- [ ] Dans les modules de `logpage`, lire les accès via `has_permission("logpage", ...)`
      et `assert_permission(...)` pour les actions critiques.
- [ ] Construire la navigation de `logpage` avec `add_mod_ui` / `add_mod` /
      `add_mod_ui_sub`.

**Étape 13 — Test de bout en bout.**
- [ ] Créer des groupes, assigner des membres, tester la réduction OU, les
      overrides individuels, le default-deny.
- [ ] Tester l'attribution : dev / super_admin (catalogue statique) vs admin
      (catalogue dynamique).
- [ ] Vérifier la validation des catalogues (écrire une clé hors catalogue).
- [ ] Vérifier le refresh (blob reconstruit) et la persistance selon le backend.
- [ ] Mettre à jour la doc consommateur (`conventions/protegR2.md`) avec le
      retour d'expérience de `logpage`.

---

## PHASE D — (Plus tard) Migration de `mbhlcore`

> `mbhlcore` est en pause et possiblement abandonné. À ne pas traiter
> maintenant. Si le projet reprend : migrer son système (groupes dans ses
> tables métier) vers le moteur générique de `protegR2`.

- [ ] (Plus tard) Adapter `mbhlcore` pour qu'il déclare son catalogue et
      délègue la construction à `protegR2`.