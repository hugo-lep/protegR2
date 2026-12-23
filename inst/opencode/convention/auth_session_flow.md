# Flux d'authentification et gestion des sessions — protegR2

> **Public visé : le développeur de `protegR2` et les agents de programmation qui
> travaillent sur le package.** Ce document fusionne l'ancien `auth_flow.md` et
> l'ancien `session_management.md` — l'authentification et la gestion des sessions
> sont indissociables dans protegR2, et les deux documents se recoupaient massivement.
>
> **Il n'est PAS destiné au package de modules consommateur** (ex. `logpage`,
> `mbhlcore`) ni au projet hôte. Pour écrire un package de modules, voir le contrat
> consommateur : `inst/files_to_copy/conventions/instruct_protegR2.md`.

---

## Vue d'ensemble

protegR2 gère l'authentification via trois mécanismes complémentaires : login
manuel (formulaire), auto-login par cookie (reconnexion transparente au refresh),
et logout. La persistance des sessions repose sur trois couches : un **token UUID**
stocké sur S3 (source de vérité), un **cookie navigateur** qui contient uniquement
ce token, et un **environnement R global** (`sessions[]`) qui trace les connexions
Shiny actives en mémoire. Cette architecture permet la détection passive de
sessions simultanées et la déconnexion automatique après inactivité, sans base de
données relationnelle.

Le principe central : **le cookie navigateur ne contient qu'un token UUID**. Toute
la validation (expiration, fingerprint, identité) se fait côté serveur sur S3. Un
cookie volé sans le fingerprint correspondant ne permet pas de se connecter.

---

## Diagramme d'architecture

```mermaid
flowchart TD
    Browser["Navigateur\n(cookie = UUID token)"]
    Shiny["Shiny Session\nsession$token (interne)"]
    UserInfo["session$userData$user_info\ntoken_value / user_auth / user_role"]
    Sessions["sessions[]\nenvironnement global R\nclé = session$token"]
    S3[("AWS S3\nsession/<token>.rds")]
    UI["output$main_ui\n(login ↔ app)"]

    Browser -->|"input$login\ninput$cookies"| Shiny
    Shiny -->|"Enregistrement à la connexion"| Sessions
    Shiny -->|"Lecture/écriture état"| UserInfo
    Shiny -->|"cookie_set_user()\ncookie_validator_delete()"| S3
    S3 -->|"Vérif 45s\nVérif throttle"| Shiny
    UserInfo -->|"renderUI réactif"| UI
    Shiny -->|"forceDisconnect"| Browser
```

---

## Les deux tokens — à ne pas confondre

| | `session$token` | `token_value` |
|---|---|---|
| Assigné par | Shiny automatiquement | Notre code au login (`UUIDgenerate()`) |
| Type | Chaîne interne Shiny | UUID v4 (122 bits aléatoires) |
| Stocké dans | `sessions[]` comme clé | S3 + cookie navigateur |
| Portée | Durée de la connexion WebSocket | `inactivity_delay` minutes |
| Rôle | Identifier la connexion dans cette instance Shiny | Identifier la session entre appareils et redémarrages |

**Relation concrète :**
```r
sessions[[session$token]] = list(
  session       = <objet session Shiny>,   # pour envoyer des messages
  valid_user_df = <1 ligne users_auth.rds> # données de l'utilisateur
)
# session$token  → identifie la connexion WebSocket
# token_value    → identifie la session multi-appareils (dans cookie + S3)
```

---

## Les 3 flux principaux

### 1. Login manuel

Déclenché par le clic sur le bouton login (`observeEvent(input$login, ...)`).
Les validations s'exécutent dans cet ordre précis — du moins coûteux au plus
coûteux :

```
input$login
  │
  ├─ 1. Verrou brute force ?        → block 30s si ≥ 5 tentatives (local session)
  ├─ 2. Champs vides ?              → rejet immédiat (trimws appliqué)
  ├─ 3. Lecture users_auth.rds      → 1 seul appel S3 pour toutes les vérifs suivantes
  ├─ 4. Username existe ?           → exactement 1 ligne (doublon aussi rejeté)
  ├─ 5. Compte actif ?              → colonne active == TRUE
  ├─ 6. Compte non expiré ?         → expire_date >= Sys.Date() (NA = jamais expire)
  └─ 7. Mot de passe bcrypt ?       → password_verify() ~100-300ms, intentionnellement lent
        │
        └─ Succès :
             ├─ Générer UUID v4 (token_value)
             ├─ Construire les permissions (build_user_permissions, si user_permissions)
             │    └─ stocker le blob dans session$userData$config_user (reconstruit à chaque login/refresh)
             ├─ Supprimer anciens tokens S3 de cet user  ← invalide sessions précédentes
             ├─ perform_login()
             │    ├─ Stocker token/user/role dans session$userData$user_info
             │    └─ cookie_set_user()
             │         ├─ Écrire session/<token>.rds sur S3
             │         └─ Poser cookie navigateur (value = token UUID)
             └─ user_auth(username)  ← déclenche renderUI → affiche l'app
```

**Pourquoi les validations dans cet ordre ?**
Les étapes 1 et 2 ne font aucun appel réseau. L'appel S3 (étape 3) n'est fait
qu'une fois, et bcrypt (étape 7) — délibérément lent — est toujours en dernier.

### 2. Auto-login par cookie

Déclenché au chargement de la page si `user_auth()` est NULL et que
`just_logged_out` est FALSE (`observe()` implicitement réactif sur ces deux valeurs).

```
Page chargée (ou user_auth() → NULL)
  │
  ├─ just_logged_out == TRUE ?  → rien (protection post-logout)
  └─ cookie_auto_login()
       ├─ Lire cookie navigateur  → token UUID
       ├─ Token absent ?          → return NULL (pas de cookie)
       ├─ Fichier S3 absent ?     → return NULL (session expirée ou invalidée)
       ├─ Lire S3 session file
       ├─ Fingerprint correspond ? → hash(IP + User-Agent) doit correspondre
       ├─ Session non expirée ?   → expiration > Sys.time()
       └─ Succès : retourne ligne S3
            │
            └─ Recharger user depuis users_auth.rds (jamais depuis cache)
               Vérifier accès host (check_host_access)
               Construire les permissions (build_user_permissions, si user_permissions)
               │    └─ stocker le blob dans session$userData$config_user (reconstruit à chaque login/refresh)
               perform_login()  ← réutilise le token existant (pas de nouveau UUID)
               user_auth(username)  ← déclenche renderUI → affiche l'app
```

**Note importante** : l'auto-login réutilise le token existant (il prolonge la
session, ne la recrée pas). Cela évite qu'un refresh multiplie les fichiers S3.

### 3. Logout

Déclenché par le bouton logout (`observeEvent(input$logout, ...)`).

```
input$logout
  │
  ├─ just_logged_out(TRUE)      ← bloque l'auto-login pendant le nettoyage
  └─ perform_logout()
       ├─ Lister tous les session/*.rds sur S3
       ├─ Supprimer : token courant + tokens expirés (nettoyage global)
       ├─ Identifier sessions Shiny actives sans token S3 valide
       ├─ Envoyer forceDisconnect à ces sessions (popup + reload)
       ├─ Retirer de l'env global sessions[]
       ├─ cookie_remove_user()   ← supprimer cookie navigateur
       └─ user_auth(NULL)        ← déclenche renderUI → affiche login
```

---

## Stockage : ce qui va où

### S3 — `session/<token_value>.rds`

Créé par `cookie_set_user()`, supprimé par `perform_logout()` et
`cookie_validator_delete()`.

| Champ | Contenu |
|---|---|
| `token_value` | UUID v4 |
| `expiration` | `Sys.time() + (inactivity_delay * 60)` |
| `finger_print` | `digest(IP)_digest(User-Agent)` |
| `username` | Identifiant de l'utilisateur |

### Cookie navigateur

| Attribut | Valeur |
|---|---|
| Nom | `config_global$protegR2$cookie_name` |
| Valeur | UUID v4 (token uniquement — rien de sensible) |
| Expiration | `inactivity_delay / (60 * 24)` jours |

### `session$userData$user_info` (mémoire, par session)

| Champ | Type | Contenu | Réactif |
|---|---|---|---|
| `valid_user` | `reactiveVal(list)` | Ligne complète de users_auth.rds | ✓ |
| `token_value` | `character` | UUID v4 | ✗ |
| `user_auth` | `reactiveVal(char)` | NULL = déconnecté \| username = connecté | ✓ |
| `user_role` | `reactiveVal(char)` | "user" \| "admin" \| "super_admin" \| "dev" | ✓ |
| `auth_status` | `reactiveVal(char)` | "checking" \| "in" \| "out" (rendu main_ui) | ✓ |

### `sessions[]` (mémoire, global)

Environnement R défini dans `global.R` du projet. Clé = `session$token` Shiny.

```r
sessions[[session$token]] <- list(
  session       = <Shiny session>,
  valid_user_df = <dataframe 1 ligne>
)
```

### `config_files/users_auth.rds` (S3)

Lu à chaque tentative de login (pas de cache) pour que les modifications d'accès
soient effectives immédiatement. Colonnes utilisées par l'authentification :
`username`, `hash_password`, `active`, `expire_date`, `role`, `inactivity_delay`,
`dev_access`.

---

## Processus de fond

### Vérification du token S3 — toutes les 45 secondes

`invalidateLater(45000)` dans un `observe()` crée un cycle qui s'exécute tant que
l'utilisateur est connecté (`req(user_auth())` stoppe le cycle au logout).

```
Toutes les 45 secondes
  │
  └─ s3exist_HL("session/<token_value>.rds") ?
       ├─ OUI → session valide, rien à faire
       └─ NON → token supprimé par un autre login (Option B)
                ├─ just_logged_out(TRUE)   ← bloque l'auto-login
                ├─ sendCustomMessage("forceDisconnect", ...)
                │    → popup navigateur + location.reload()
                └─ user_auth(NULL)         ← retour à la page de login
```

**Pourquoi S3 et non `get_cookie()` ?**
`input$cookies` est une snapshot au chargement initial — il ne se met jamais à jour
pendant la session. Après un `set_cookie()`, il reste figé sur l'ancienne valeur.
S3 est la seule source de vérité cohérente.

### Rafraîchissement du cookie — toutes les 4 minutes d'activité

`throttle(reactive(reactiveValuesToList(input)), 240000)` écoute toutes les
interactions utilisateur, limitées à une exécution max toutes les 4 minutes.

```
Interaction utilisateur (clic, frappe, etc.)
  │
  └─ Seulement si connecté
       ├─ Token S3 existe et non expiré ?
       │    └─ OUI → cookie_set_user() : renouvelle expiration S3 + cookie
       └─ NON → session invalide détectée
                just_logged_out(TRUE) + user_auth(NULL)
```

---

## Détection de session simultanée (Option B)

Quand un utilisateur se connecte sur un 2e appareil, l'ancienne session est
invalidée **passivement** — elle le découvre lors de la prochaine vérification
(dans les 45 secondes).

```mermaid
sequenceDiagram
    participant D1 as Appareil 1 (session active)
    participant S3 as AWS S3
    participant D2 as Appareil 2 (nouveau login)

    D2->>S3: cookie_validator_delete("alice")\n→ supprime session/UUID-A-1.rds
    D2->>S3: cookie_set_user()\n→ crée session/UUID-A-2.rds
    Note over D1: Boucle 45s se déclenche
    D1->>S3: s3exist_HL("session/UUID-A-1.rds")
    S3-->>D1: FALSE (fichier supprimé)
    D1->>D1: just_logged_out(TRUE)\nuser_auth(NULL)
    D1->>D1: forceDisconnect popup\n→ page de login
```

**Fenêtre de coexistence** : les deux sessions coexistent pendant au plus 45
secondes — acceptable car le token S3 est déjà invalide dès le 2e login.

---

## Logout complet vs. fermeture d'onglet

| Action | `perform_logout()` | `onSessionEnded()` |
|---|---|---|
| Contexte | Clic bouton — contexte réactif actif | Fermeture WebSocket — contexte réactif détruit |
| Suppression S3 | ✅ Token courant + tokens expirés | ❌ Expiration naturelle |
| `sessions[]` | ✅ Nettoyage ciblé | ✅ `rm(list = session$token)` |
| Cookie navigateur | ✅ `cookie_remove_user()` | ❌ Impossible |
| forceDisconnect | ✅ Envoyé aux sessions concurrentes | ❌ Impossible |
| `user_auth(NULL)` | ✅ | ❌ reactiveVal inaccessible |

`onSessionEnded()` fait le strict minimum (supprimer l'entrée de `sessions[]`)
car Shiny a déjà détruit le contexte réactif. Tout le reste est délégué à
l'expiration naturelle ou au prochain login de l'utilisateur.

---

## Le flag `just_logged_out`

Sans ce flag, un logout déclencherait immédiatement un auto-login :

```
Logout → user_auth(NULL) → observe auto-login se déclenche
       → cookie encore dans le navigateur (suppression async)
       → reconnexion immédiate !
```

`just_logged_out(TRUE)` bloque l'observe d'auto-login pendant le nettoyage.
Il repasse à `FALSE` au prochain clic sur le bouton login (login manuel).

---

## Sécurité

| Mécanisme | Implémentation |
|---|---|
| Hachage bcrypt | `sodium::password_store()` / `password_verify()` — lent intentionnellement |
| Tokens UUID v4 | 122 bits aléatoires — infalsifiables |
| Fingerprint | `digest(IP) + digest(User-Agent)` — cookie volé ≠ accès depuis autre appareil |
| Session unique | Nouveau login supprime tous les anciens tokens S3 de l'utilisateur |
| Détection simultanée | Boucle 45s vérifie existence du token sur S3 |
| Protection brute force | 5 tentatives → verrou 30s (local session — verrou S3 persistant prévu en Phase 2.6) |
| Séparation des données | Cookie = token UUID uniquement. Fingerprint et expiration sur S3 uniquement |

**Faiblesses connues documentées dans `inst/opencode/plan.md`** :
- Verrou brute force local (reset au refresh) — Phase 2.7 (verrou S3 persistant à discuter)
- Fingerprint basé sur IP + User-Agent (User-Agent falsifiable)
- Pas de flag HttpOnly/Secure explicite sur le cookie

---

## Référence du code

| Composant | Fichier | Fonctions clés |
|---|---|---|
| Orchestration | `R/100_protegR2_server.R` | `protegR2_server()` |
| Blocs serveur (login, auto-login, 45s, renderUI) | `R/100_server_blocks.R` | `server_auto_login()`, `server_render_main()`, etc. |
| Login / Logout | `R/service_auth.R` | `perform_login()`, `perform_logout()` |
| Cookie & session S3 | `R/model_session.R` | `cookie_set_user()`, `cookie_remove_user()`, `cookie_auto_login()`, `cookie_validator_delete()` |
| Fingerprint & IP | `R/service_fingerprint.R` | `get_fingerprint()`, `fetch_client_ip()` |
| Permissions (build au login) | `R/service_permissions.R` | `build_user_permissions()` |
| Environnement sessions | `global.R` du projet | `sessions <- new.env()` |
| UI login | `R/` du projet (copié) | `protegR2_login_ui()` |

---

## Glossaire

| Terme | Définition |
|---|---|
| `token_value` | UUID v4 généré à chaque login, identifie la session sur S3 |
| `user_auth` | reactiveVal central — NULL = déconnecté, username = connecté |
| `auth_status` | reactiveVal "checking" \| "in" \| "out" — pilote la bascule splash/login/app |
| `just_logged_out` | Flag anti-reconnexion immédiate après logout volontaire |
| `sessions[]` | Environnement global R listant toutes les sessions Shiny actives |
| fingerprint | Hash de l'IP + User-Agent, vérifié à chaque auto-login |
| Option B | Mécanisme de détection de session simultanée par invalidation passive du token S3 |
| `inactivity_delay` | Délai d'inactivité en minutes avant expiration, défini par utilisateur dans users_auth.rds |