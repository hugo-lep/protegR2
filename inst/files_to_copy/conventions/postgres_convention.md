# Conventions PostgreSQL — pour un package/projet utilisant protegR2

> **Public visé : le projet hôte et les packages enfants (modules) qui utilisent
> PostgreSQL** dans une application protegR2. Ce document explique **comment créer
> tes propres tables** en respectant les conventions de protegR2.
>
> Le détail technique complet de l'infrastructure (création de DB, grants, schéma
> interne `protegr2`, credentials) vit dans les conventions internes de protegR2 :
> `inst/opencode/convention/postgres_conventions.md`.

---

## 1. Principe général

Dans une application protegR2 avec PostgreSQL, chaque couche a son emplacement :

- **Une DB par projet/client** — isolation complète des données.
- **Un schéma par package R** — séparation claire des responsabilités.
- **Un user PostgreSQL par DB** — credentials séparés, permissions minimales.

**Règle d'or** : chaque package crée ses tables **dans son propre schéma** et ne
lit/écrit **jamais** dans le schéma d'un autre package (ni dans le schéma
`protegr2`, qui est réservé à protegR2).

---

## 2. Nommage

| Élément | Convention | Exemple |
|---|---|---|
| DB | Nom du projet ou client | `finance`, `avn_pascan` |
| Schéma | Nom du package R (minuscules, sans tirets) | `logpages`, `stocktools` |
| User PostgreSQL | Même nom que la DB | `finance`, `avn_pascan` |

---

## 3. Créer tes tables dans TON schéma

Chaque table est **préfixée du nom de ton schéma** :

```sql
-- Tables créées par le package {logpages}, dans le schéma logpages
SELECT * FROM logpages.ma_table WHERE ...;
SELECT * FROM logpages.pages_de_log WHERE ...;
```

Tu crées tes tables uniquement dans ton schéma. Tu ne touches jamais au schéma
`protegr2` (géré par protegR2) ni aux schémas des autres packages.

> Si ton package a besoin d'un schéma, il est créé par le projet hôte lors de la
> mise en place de la DB (ou par une fonction d'init de ton package). Voir les
> conventions internes protegR2 pour le SQL de création du schéma.

---

## 4. Ce que tu ne fais PAS

- **Ne touche pas au schéma `protegr2`** : il est géré par protegR2 (tables
  `user_config`, et les tables de permissions `group_permissions`,
  `group_members`). Ton package ne le lit ni ne l'écrit.
- **Ne lis/écris pas dans le schéma d'un autre package** : tu accèdes au
  stockage via tes propres objets S3/DB, pas via les schémas des autres.
- **N'ouvre pas de connexion DB pour l'auth/permissions** : protegR2 gère ça via
  `session$userData$pool`. Tu n'introduis une dépendance `pool`/`DBI`/`RPostgres`
  que si ton module lit lui-même des **données métier** dans PostgreSQL.

---

## 5. Accès aux données protegR2 (si nécessaire)

L'état de session protegR2 est accessible via `session$userData` (pool postgres,
config_global, config_user). Tu ne répliques pas la logique d'auth/permissions —
tu la **consommes** via les helpers de protegR2.

---

*Voir aussi le contrat consommateur `instruct_protegR2.md` pour écrire un package
de modules compatible protegR2.*