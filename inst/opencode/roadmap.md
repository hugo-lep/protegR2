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
- Convention à documenter pour les packages enfants (dans
  `inst/files_to_copy/conventions/`).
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

---

## Organisation des dossiers docs (décision Hugo)

| Dossier | Rôle | Copié dans les projets ? |
|---|---|---|
| `inst/files_to_copy/conventions/` | **Contrat consommateur** + conventions à respecter par un projet/package qui utilise protegR2. **Contient tout ce qui était dans `inst/docs/`.** | **Oui** (à automatiser éventuellement) |
| `inst/opencode/` | Dossier de travail quand on code avec un agent (roadmap, notes, plan). | Non |
| `inst/opencode/plan.md` | Plan de développement interne (hors-permissions), source de vérité des priorités. | Non |

> Note : à date, aucune copie automatique n'est implémentée — tout est manuel.
> Le dossier `inst/files_to_copy/conventions/` est le **livrable** ; l'éventuelle
> automatisation de la copie est à discuter plus tard.

---

## PHASE A — Mise à jour et réorganisation des fichiers docs (étapes 1-13)

> Objectif : aligner la documentation sur l'architecture décidée ci-dessus, et
> réorganiser les dossiers. **Aucune logique métier n'est changée dans cette
> phase.**

### A1. Réorganiser les dossiers de documentation

> **Principe (décidé avec Hugo)** : ne pas déplacer les fichiers `inst/docs/` en
> bloc. **Évaluer chaque fichier** pour décider s'il est :
> - une **convention interne** (pour développer le package `protegR2`), ou
> - un **contrat consommateur** (pour un package qui a un ou des modules Shiny
>   utilisés avec protegR2, ex. `logpage`, `mbhlcore`).
>
> Chaque fichier est évalué **ensemble, un par un**, et sa destination est
> décidée à chaque étape. On ne décide pas tout de suite en bloc.

**Étape 1 — Préparer les dossiers cibles et supprimer le fichier vide.**
- [x] `protegR2_overview_s3.md` (fichier **vide**, 0 octet) — **supprimé**
      (l'info est couverte par `architecture.md`).
- [x] Créer `inst/files_to_copy/conventions/` (destination des **contrats
      consommateur**) — contient `instruct_protegR2.md` et `postgres_convention.md`.
- [x] Déterminer le dossier des **conventions internes** → **`inst/opencode/convention/`**
      (tranché pendant l'étape 2).

**Étape 2 — Inventaire + évaluation de tous les fichiers `inst/` (fichier par fichier, avec Hugo).**
> **Règle d'évaluation** : la **structure conservée est celle discutée ensemble**
> (voir « Architecture décidée »). Pour chaque fichier, on décide :
> - **nature** : convention interne / contrat consommateur / autre ;
> - **destination** : déplacer / garder / **merger** avec un autre / supprimer ;
> - si une idée d'un fichier semble **meilleure** que notre structure, on la
>   **requestionne** avant de la garder — rien n'est figé.
>
> On peut merger plusieurs fichiers (ex. fusionner deux docs qui se recoupent).
> La destination de chaque fichier est décidée **un par un**, ensemble.

> **Dossier des conventions internes créé : `inst/opencode/convention/`**
> (destination des docs de conception interne, moins généraliste que `docs/`).

- [x] `auth_flow.md` + `session_management.md` — **conventions internes**
      (destinées à l'IA opencode / dev). **MERGÉS** en un seul document
      `inst/opencode/convention/auth_session_flow.md` (les deux se recoupaient
      massivement : stockage, user_info, processus de fond, Option B). Sections
      uniques de chacun conservées (logout complet vs fermeture, flag
      `just_logged_out`, ordre des validations, sécurité). Les deux fichiers
      originaux sont supprimés.
- [x] `protegR2.md` — **convention interne** (dev + agent de protegR2, **pas**
      package consommateur ni projet hôte). **Déplacé** vers
      `inst/opencode/convention/protegR2.md`. En-tête précisé, contenu mis à jour
      (config_user construit, permissions groupes OU + overrides + catalogue).
      **Doublons retirés** : le tableau `user_info` (redondant avec `auth_flow.md`)
      est remplacé par une **référence** vers `auth_flow.md`.
- [x] `layout_architecture.md` — **convention interne**. **Déplacé** vers
      `inst/opencode/convention/layout_architecture.md`. Références de fichiers
      obsolètes corrigées (`R/protegR2.R` → `R/100_protegR2_ui.R`,
      `R/100_protegR2_server.R` + `R/100_server_blocks.R`).
- [x] `config_system.md` — **convention interne** (Option A). **Déplacé** vers
      `inst/opencode/convention/config_system.md`. En-tête précisé (public dev/agent
      protegR2). Références de fichiers obsolètes corrigées (`R/protegR2.R` →
      `R/100_protegR2_ui.R` / `R/100_protegR2_server.R`).
- [x] `postgres_conventions.md` — **split en deux** :
  - **convention interne** → `inst/opencode/convention/postgres_conventions.md`
    (infra complète : nommage, schéma `protegr2` **mis à jour avec
    `group_permissions` / `group_members`**, credentials, SQL). Pied de page
    corrigé.
  - **fichier simplifié projet hôte** → `inst/files_to_copy/conventions/postgres_convention.md`
    (comment créer ses tables dans SON schéma selon la convention, ne pas toucher
    au schéma `protegr2`).
- [x] `architecture.md` — **convention interne allégée** →
      `inst/opencode/convention/architecture.md`. **Réécrit** pour refléter le
      code réel : carte fichier→fonctions à jour (split D/E fait : `100_*.R`,
      `200_config.R`, `300_demo.R`), inventaire des **43 exports** (entrée de
      l'audit), graphe de dépendances (moteur générique `group_*`, plus de
      `mbhlcore`). Jeté : vue d'ensemble (redondante), monolithe (dépassé),
      stockage (dans `auth_session_flow.md`), tests (faux — 111 tests
      inexistants). Décision : garder comme **index statique** du package
      (où sont les choses), référencé par les docs de fonctionnement.
- [x] **Supprimé le dossier `inst/docs/`** (vide après déplacement + artefacts
      `.html` obsolètes supprimés : `auth_flow.html`, `config_system.html`,
      `layout_architecture.html`).
- [x] `inst/package_dev/plan.md` — **déplacé vers `inst/opencode/plan.md`**
      (dossier de travail agent) et **mis à jour** : références de fichiers
      obsolètes corrigées, Phase 6 (permissions) **remplacée** par une redirection
      vers ce roadmap, section 2.8 (tests) marquée comme à relancer (`tests/`
      inexistant en réalité), 2.9 (refactor) marqué fait. Le dossier
      `inst/package_dev/` ne contient plus que `dev.R` (brouillon de l'utilisateur,
      conservé tel quel).
- [x] `instruct_protegR2.md` — **contrat consommateur** (guide d'écriture pour
      l'IA). **Évalué : va dans `inst/files_to_copy/conventions/`. Déplacé et mis
      à jour** avec l'architecture décidée (catalogue `inst/data/permissions.rds`,
      clé `package.module.permission`, groupes OU + overrides, `config_user`
      construit par protegR2 dans `session$userData`). Dossier `inst/instruction/`
      supprimé (vide). Merger avec `protegR2.md` **annulé** (publics différents).
- [x] `inst/brouillon/` (`app_bslib.R`, `app_bslib3.R`, `claude_bslib1.R`) —
      **code mort / brouillons** → **supprimés** (prototypes de design UI :
      badges animés, panneaux flottants, navigation sidebar/corps — concepts déjà
      intégrés dans `helpers_badge.R`, `protegr2_dropdown_panel`, templates).
- [x] `inst/temp_R_files/` — **nettoyé** : supprimés `app.R`, `protegR_dev.R`
      (launchers de test avec credentials AWS en clair), `inactivity_all_sessions.R`
      (ancien API), `standby/` (ancien package `protegR`, dispo dans git),
      `experimental/` (vide). **Conservé `add_mod.R`** (`add_mod_ui`/`add_mod_ui_sub`)
      comme **inspiration** pour une future fonction de navigation conditionnelle
      par permission (« if permission » dans le UI à la connexion — voir Phase B,
      fonctions de construction du menu).

**Étape 3 — Reclasser `protegR2.md` comme convention interne.** *(FAIT, merger annulé)*
> `protegR2.md` documente le **fonctionnement interne de protegR2** (état de
> session, setup du projet, async) — destiné au **dev de protegR2 + agent de
> programmation**, pas au package de modules (ni au package hôte). Il ne va donc
> **pas** dans `inst/files_to_copy/conventions/`.
- [x] Déplacé vers `inst/opencode/convention/protegR2.md`.
- [x] En-tête précisé : public visé = dev/agent de protegR2, pas package consommateur
      ni projet hôte. Sources de vérité corrigées (`inst/docs/` → `conventions/`).
- [x] **Doublons retirés** : le tableau `user_info` (redondant avec `auth_flow.md`)
      est remplacé par une **référence** vers `auth_flow.md` / `session_management.md`.
- [ ] **Reste à faire** : copier les sections réellement utiles au **package de
      modules** depuis `protegR2.md` vers `instruct_protegR2.md` :
      - §7 « Tester un module sans app hôte » (contrat de simulation de session).
      - toute section i18n pertinente pour un module (ajout de clés).

**Étape 4 — Corriger les références internes vers les nouveaux chemins.**
- [x] `conventions/postgres_conventions.md` (pied de page « maintenu dans
      inst/docs/… ») — corrigé (renvoie vers `inst/opencode/convention/` +
      version projet hôte).
- [x] `inst/package_dev/plan.md` → `inst/opencode/plan.md` (réf. `inst/docs/…`
      supprimées lors de la réécriture, voir Étape 2).
- [x] `AGENTS.md` (réf. `inst/docs/*.md`) — corrigé (voir Étape 2).

### A2. Aligner le contenu des docs sur l'architecture décidée

**Étape 5 — `conventions/protegR2.md` §4.3 « Permissions granulaires ».** (contrat consommateur)
- [x] Documenter la **sémantique** : default-deny, groupes OU, override individuel.
- [x] Documenter le **flux de construction** (build au login/refresh) et le fait
      que le résultat vit dans `session$userData$config_user`.
- [x] Documenter le **catalogue** `inst/data/permissions.rds` (ce que le package
      consommateur doit fournir, la hiérarchie `package → module → permission`).
- [x] Documenter `has_permission()` / `assert_permission()` (signatures + lecture
      `config_user$<package>$<module>$<permission>`) — ajouté à §4.3.
- [x] Préciser la règle : le package consommateur lit **uniquement**
      `config_user$<package>` et ne touche jamais aux tables `group_*` — ajouté à §4.3.

**Étape 6 — `conventions/architecture.md` : remplacer la référence mbhlcore par le modèle générique.**
- [x] **Fait par réécriture** (voir Étape 2) : le doc est désormais un index
      allégé aligné sur le moteur générique `group_*` (graphe de dépendances,
      inventaire des 43 exports). Toute référence `mbhlcore` / `personnel_*`
      est sortie.
- [ ] **Code (dépendance de doc)** : renommer `service_permissions.R` si
      l'architecture est validée (décision de Phase B, pas de doc).

**Étape 7 — `inst/opencode/convention/config_system.md` : flags permissions dans `config_global$protegR2`.**
- [x] Documenter `user_permissions` (TRUE/FALSE) et `user_config_backend`
      (déjà présent dans le template) dans la structure de `config_global$protegR2`.
- [x] Ajouter la sous-structure de config liée aux permissions (emplacement des
      tables `group_*`, activation, backend) — paragraphe « Sous-structure des
      permissions » ajouté dans `config_system.md`.

**Étape 8 — `inst/opencode/convention/postgres_conventions.md` : tables de permissions.**
- [x] §« Schéma protegr2 — tables standards » : ajouté `group_permissions`
      (group_name, package, module, permission — pas de colonne `access`) et
      `group_members` (group_name, username) + leurs colonnes et clés.
- [x] Précisé que ces tables sont créées/gérées par `protegR2` (générique),
      pas par les packages consommateurs.

**Étape 9 — `inst/opencode/convention/auth_session_flow.md` : intégrer le build au login.**
- [x] `build_user_permissions()` ajouté dans le flux du login manuel (après
      l'étape 7 bcrypt, avant `user_auth(username)`) et dans l'auto-login
      (voir les § « Login manuel » et « Auto-login » du document fusionné).
- [x] Documenter le stockage de `config_user` dans `session$userData` et sa
      reconstruction au refresh.
- [x] Vérifier que `session$userData$config_user` (blob permissions) est bien
      mentionné dans le document (reconstruit à chaque login/refresh) — précisé
      dans les deux flux (login manuel + auto-login).

**Étape 10 — `inst/opencode/convention/layout_architecture.md` : rien à changer pour les permissions**, mais vérifier que les références de chemins de fichiers sont à jour après le déplacement. — [x] Vérifié : aucun chemin obsolète (`R/protegR2.R`, `inst/docs`, `package_dev`) dans le doc ; chemins `100_*.R` / `helpers_ui.R` déjà corrects.

**Étape 11 — `plan.md` : mettre à jour la Phase 6 (permissions).**
- [x] **Fait lors du déplacement** (Étape 2) : la Phase 6 de `inst/opencode/plan.md`
      est **remplacée** par une redirection vers ce roadmap — l'ancien système
      (`mbhlcore`, JSONB unique, `registries`) n'est plus documenté comme cible.
      La Phase 3 (modules config) est notée indépendante du moteur de permissions.

**Étape 12 — `AGENTS.md` : mise à jour des références et de l'état.**
- [x] Chemin `inst/docs/*.md` → `inst/opencode/convention/` + 
      `inst/files_to_copy/conventions/` (fait).
- [x] Note sur `inst/opencode/roadmap.md` (source de vérité des permissions) —
      ajoutée dans AGENTS.md et `protegR2.md` (CLAUDE.md supprimé, remplacé par
      AGENTS.md).
- [x] Organisation des dossiers docs documentée dans le roadmap
      (section « Organisation des dossiers docs »).

**Étape 13 — Copie automatique des conventions dans le projet.**
- [x] Ajouté le paramètre `conventions = TRUE` à `protegR2_init_project()`
      (`R/protegR2_init.R`), qui copie `files_to_copy/conventions/` vers
      `inst/conventions/` du projet.
- [x] Nom du paramètre **décidé : `conventions = TRUE`** (spécifique — option
      `inst = TRUE` générique rejetée pour éviter la complexité des exclusions).
- [x] Copie **générique** : la liste des fichiers du dossier `conventions/` est
      lue dynamiquement (pas codée en dur) → ajouter un fichier au dossier ne
      demande aucune modification de code.
- [x] Cohérence avec les paramètres existants vérifiée : `conventions` ne
      touche pas à `background`/`app`/`R_files` (destination distincte
      `inst/conventions/`). Logique `ask_overwrite` réutilisée.
- [x] Doc roxygen de `protegR2_init_project()` + template
      `01_protegR2_start.R` mis à jour (`conventions = TRUE` ajouté à l'appel).
- [x] Syntaxe validée (`parse()` OK) + logique de copie testée en isolation
      (2 fichiers copiés).

> **Fin de la Phase A** : la documentation est alignée sur l'architecture
> décidée, aucun code métier n'a changé (sauf l'étape 13, qui touche
> `protegR2_init_project()`). Le projet reste fonctionnel.

---

## PHASE B — Implémentation du moteur générique de permissions

> Objectif : coder le moteur dans `protegR2` (générique), sans référence à un
> package consommateur. Ordre : fondation (données) → moteur → API → intégration
> → fonctions de construction UI → module d'administration → init projet.

### B1. Fondation — accès aux données de permissions

**Étape 14 — Créer les fonctions d'accès aux tables `group_*` (génériques).**
- [ ] `group_permissions` : lecture (par groupe, par user), écriture, suppression.
- [ ] `group_members` : ajouter/retirer un membre, lister les groupes d'un user.
- [ ] Brancher sur le backend (`s3` / `postgres` / `local` / `none`).

### B2. Le moteur

**Étape 15 — Réécrire `build_user_permissions()` pour le modèle générique.**
- [ ] Signature : `build_user_permissions(session)` (lit l'utilisateur, le backend
      et les catalogues depuis `session$userData`).
- [ ] Flux : `group_members(username)` → `group_permissions` (groupes) → réduction
      OU → overrides depuis `get_user_config()` → blob aplati.
- [ ] Stocker le résultat dans `session$userData$config_user`.
- [ ] Supprimer toute référence à `mbhlcore` / `personnel_id` / `protegr2_user_id`.
- [ ] Brancher selon `config_global$protegR2$user_config_backend`.

**Étape 16 — Implémenter la découverte + validation des catalogues.**
- [ ] `protegR2_permissions_init(...)` : enregistre les catalogues des packages
      consommateurs (depuis leur `inst/data/permissions.rds`), y compris le petit
      catalogue de protegR2.
- [ ] Validation : une clé `package.module.permission` écrite dans
      `group_permissions` doit exister dans le catalogue du package concerné.
- [ ] Appeler cette validation à chaque écriture dans `group_permissions`.

### B3. API publique

**Étape 17 — Exposer l'API publique de permissions.**
- [ ] `has_permission(package, module, permission)` — TRUE/FALSE, retrouve
      `config_user` automatiquement via `getDefaultReactiveDomain()` (paramètre
      `config_user` optionnel pour tests / hors réactif).
- [ ] `assert_permission(package, module, permission)` — stoppe si refus.
- [ ] Exporter : `has_permission`, `assert_permission`, `build_user_permissions`,
      `protegR2_permissions_init` (+ helpers de tables internes).
- [ ] Vérifier la cohérence des signatures (tout est neuf, aucun appelant existant).

### B4. Intégration dans le flux d'auth

**Étape 18 — Brancher le build au login manuel et à l'auto-login.**
- [ ] Dans `100_server_blocks.R`, après `check_host_access()`, appeler
      `build_user_permissions()` et stocker dans `session$userData$config_user`.
- [ ] Le faire **aux deux endroits** (login manuel + `server_auto_login`).
- [ ] Respecter le flag `user_permissions` : si `FALSE`, ne rien construire.

**Étape 19 — Mettre à jour `get_user_config()` / `set_user_config()` si besoin.**
- [ ] Vérifier que les overrides individuels vivent bien dans `config_user` et
      sont lus par `build_user_permissions()`.
- [ ] S'assurer que `config_user$<package>$<module>$<permission>` est cohérent
      entre le build, `has_permission()` et les modules.

### B5. Fonctions de construction du menu (par permission)

**Étape 20 — Créer `add_mod_ui`, `add_mod_ui_sub`, `add_mod`.**
- [ ] `add_mod_ui(ui, title, value, icon, package, module, permission)` — page
      simple → `nav_panel()` ou `NULL`.
- [ ] `add_mod_ui_sub(ui, title, value, icon, package, module, permission)` —
      sous-item, même logique.
- [ ] `add_mod(title, icon, ...)` — conteneur déroulant : filtre les `NULL`,
      **0** sous-item → `NULL`, **≥ 1** → `nav_menu()` (toujours, pas de "drop").
- [ ] `permission = NULL` = toujours visible ; `has_permission()` retrouve
      `config_user` seul.

### B6. Module d'administration des permissions

**Étape 21 — Créer le module d'administration des permissions.**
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

**Étape 22 — Créer les tables de permissions + groupes par défaut à l'init.**
- [ ] Ajouter à `protegR2_setup()` / `protegR2_init_postgres()` la création des
      tables `group_permissions` / `group_members`.
- [ ] Créer le groupe « super-admin » et y ajouter l'utilisateur « super-admin »
      (membre initial unique) à l'initialisation d'un projet.
- [ ] Ajouter `config_global$protegR2$permissions` à l'init / template
      `01_protegR2_start.R`.

### B8. Tests

**Étape 23 — Tests unitaires du moteur.**
- [ ] `build_user_permissions` : réduction OU, override individuel, default-deny,
      3 backends (mock S3/postgres/local).
- [ ] Validation des catalogues (clé existante / inexistante).
- [ ] `has_permission` (auto-détection + paramètre optionnel) / `assert_permission`.
- [ ] `add_mod_ui` / `add_mod_ui_sub` / `add_mod` (0 / 1 / ≥ 2 sous-items).

---

## PHASE C — Validation avec le package `logpage`

> Objectif : prouver que le moteur est générique en l'utilisant sur `logpage`,
> sans rien hardcoder dans `protegR2`.

**Étape 24 — Préparer `logpage` (catalogue).**
- [ ] Créer `inst/data/permissions.rds` dans `logpage` : hiérarchie des modules du
      package et leurs permissions.
- [ ] Ajouter les clés i18n nécessaires (pages de config, permissions).
- [ ] Ajouter `logpage` à `config_global$protegR2$permissions`.

**Étape 25 — Brancher `logpage` sur le moteur.**
- [ ] Appeler `protegR2_permissions_init(...)` avec le catalogue de `logpage`
      dans le `global.R` du projet de test.
- [ ] Dans les modules de `logpage`, lire les accès via `has_permission("logpage", ...)`
      et `assert_permission(...)` pour les actions critiques.
- [ ] Construire la navigation de `logpage` avec `add_mod_ui` / `add_mod` /
      `add_mod_ui_sub`.

**Étape 26 — Test de bout en bout.**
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