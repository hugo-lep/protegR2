# ══════════════════════════════════════════════════════════════════════════════
# 01_protegR2_start.R  —  MODE : postgres
# ══════════════════════════════════════════════════════════════════════════════
#
# Ce fichier est copié par protegR2_init(mode = "postgres") vers le projet, sous
# le nom 01_protegR2_start.R. Il configure un projet qui stocke sa configuration
# utilisateur (config_user) dans PostgreSQL.
#
# Pour un projet "none" (zéro S3) → protegR2_init(mode = "none")
# Pour un projet "s3"            → protegR2_init(mode = "s3")
#
# Ce package sert à ajouter un système d'authentification à une "shiny app".
#
# Pré-requis au projet:
#   - Un compte S3/AWS, un bucket et un IAM (idéalement avec accès au dossier principal seulement)
#     ⚠️ Même en postgres, users_auth.rds (l'auth) reste SUR S3 — d'où l'étape 3.
#   - Idéalement un compte GitHub : sauvegarde et passerelle vers le VPS
#   - Une instance PostgreSQL sur le VPS (user_config_backend = "postgres")


# ------ Étape 1 : Copier les fichiers du package dans le projet ---------------

library(protegR2)

# Copie les fichiers de base dans le projet (ui.R, server.R, global.R, R/, www/)
# conventions = TRUE copie les contrats pour packages consommateurs vers inst/conventions/
protegR2_init_project(background = TRUE, app = TRUE, R_files = TRUE, conventions = TRUE)

# Copie le template de navigation — choisir parmi :
# "sidebar" | "navbar" | "fluid" | "fillable" | "fixed" | "sidebarHL"
protegR2_init_layout("fluid")


# ------ Étape 2 : Installer les packages --------------------------------------

# Packages CRAN (inclut RPostgres pour le backend postgres)
renv::install(c("here", "shiny", "tidyr", "purrr", "readr",
                "dplyr", "shinyWidgets", "uuid", "stringr",
                "sodium", "cookies", "shinyjs", "glue", "pool", "DBI",
                "RPostgres"))

# Packages maison (remplacer par le chemin local ou GitHub)
# renv::install(c("hugo-lep/protegR2@dev", "hugo-lep/utilsHL", "hugo-lep/s3db"))


# ------ Étape 3 : Configurer l'accès S3 --------------------------------------
# ⚠️ Requis même en postgres : users_auth.rds (l'auth) reste sur S3.

# Enregistre les coordonnées du bucket S3 dans le projet (ajouté à .gitignore)
set_config_s3_location(
  s3_bucket      = "mon_bucket",
  s3_main_folder = "mon_dossier",
  secure_key     = "cle_secrete",
  config_path    = TRUE
)

# Enregistre les credentials AWS S3 (ajouté à .gitignore)
set_config_s3_access(
  s3_ACCESS_KEY_ID     = "abc",
  s3_SECRET_ACCESS_KEY = "abc",
  s3_REGION            = "",
  s3_ENDPOINT          = "s3.bhs.io.cloud.ovh.net",
  config_path          = TRUE
)

# Vérifie la connexion S3
s3_connection_HL()


# ------ Étape 4 : Définir et enregistrer config_global sur S3 ----------------

config_global <- list(

  protegR2 = list(

    # ── Connexion & cookie ──────────────────────────────────────────────────
    dns         = "https://mon-app.example.com",  # URL publique — utilisée pour fetch_client_ip()
    cookie_name = "mon_app",                       # nom du cookie navigateur (unique par projet)

    # ── Langue ──────────────────────────────────────────────────────────────
    lang_choice  = TRUE,
    lang_options = list(
      fr = list(mini_label = "FR", label = "Français"),
      en = list(mini_label = "EN", label = "English"),
      es = list(mini_label = "ES", label = "Español")
    ),
    lang_default = "fr",

    # ── Interface ───────────────────────────────────────────────────────────
    header_title = "Mon App",

    # Spec de thème sérialisable pour S3 (fallback si global.R ne définit pas theme).
    # protegR2_make_theme() lit cette valeur et construit un bs_theme(version=5, ...).
    # Dans global.R du projet, écraser avec un bs_theme() complet si souhaité :
    #   config_global$protegR2$theme <- theme_avn()
    # (les objets bs_theme contiennent des environnements R non sérialisables en RDS —
    #  ils ne peuvent pas être stockés ici, uniquement injectés en mémoire dans global.R)
    theme = list(
      bootswatch = "darkly",
      primary    = "#3c8dbc"
    ),

    # ── Toggle dark/light (optionnel) ───────────────────────────────────────
    # FALSE (défaut) : aucun toggle, thème unique.
    # TRUE           : toggle visible dans le header — bascule data-bs-theme sur <html>
    #                  (dark ↔ light, instantané, sans rechargement CSS).
    #                  La préférence est sauvegardée dans config_user$protegr2$dark_mode.
    #                  Le thème doit porter les deux modes (ex: theme_avn() dans global.R).
    light_dark = TRUE,

    ga_id = NULL,   # Google Analytics ID (ex: "G-XXXXXXXXXX"), NULL = désactivé

    # ── Sécurité ────────────────────────────────────────────────────────────
    security = list(
      token_check_interval_s = 45,      # vérification token toutes les N secondes
      cookie_throttle_ms     = 240000,  # throttle refresh cookie (4 minutes)
      max_login_attempts     = 5,       # tentatives avant verrou temporaire
      lockout_duration_s     = 30,      # durée du verrou en secondes

      # Hosts dont l'accès est restreint aux utilisateurs avec dev_access = TRUE
      # (le rôle "dev" passe toujours). Laisser NULL pour désactiver.
      # Format "hostname + pathname" :
      #   sous-domaine : "voyages-dev.avnumbers.ca/"
      #   sous-dossier : "avnumbers.ca/monapp_dev/"
      restricted_hosts = NULL,

      # En développement local uniquement : simule un host restreint sans déployer.
      # Décommenter dans global.R du projet. Ne jamais mettre une valeur ici.
      override_host = NULL
    ),

    # ── Page de login ───────────────────────────────────────────────────────
    login = list(
      background_img = "/images/background.png",  # chemin relatif Shiny (inst/app/www/)
      welcome_text   = NULL,                       # texte optionnel sous le titre
      logo_url       = NULL,                       # logo optionnel au-dessus du formulaire
      card_width_px  = 420                         # largeur max de la card de login (px)
    ),

    # ── Backend config utilisateur ───────────────────────────────────────────
    # MODE "postgres" : config par utilisateur dans la table protegr2.config_user
    user_config_backend = "postgres",

    # ── Permissions granulaires (optionnel) ──────────────────────────────────
    # FALSE (défaut) : tous les utilisateurs ont le même accès, seuls les rôles
    #                  protegR2 (user/admin/super_admin/dev) font la différence.
    # TRUE           : permissions granulaires activées — chaque utilisateur peut
    #                  avoir des accès différents à l'intérieur d'un même rôle.
    #                  Requiert user_config_backend = "s3" ou "postgres".
    #                  Requiert protegR2_permissions_init(registries = list(...))
    #                  dans global.R du projet.
    user_permissions = FALSE,

    # ── Connexion PostgreSQL (requis si user_config_backend = "postgres") ──
    db = list(
      host     = "localhost",  # tunnel SSH en local, IP VPS en prod
      port     = 5432,
      dbname   = "mon_projet",
      user     = "mon_projet",
      password = "..."
    )

  )

  # ── Autres packages ─────────────────────────────────────────────────────────
  # Ajouter ici les configs spécifiques à chaque package utilisé dans le projet.
  # ,
  # stocktools = list(
  #   api_key = "...",
  #   option  = TRUE
  # )
)

# Enregistrement sur S3
s3saveRDS_HL(config_global, object_name = "config_files/config_global.rds")
message("✅ config_global enregistré sur S3.")


# ------ Étape 5 : Créer la DB PostgreSQL --------------------------------------
#
# À faire en superuser dans psql (sudo -u postgres psql) :
#
#   CREATE DATABASE mon_projet;
#   CREATE USER mon_projet WITH PASSWORD 'mot_de_passe';
#   GRANT CONNECT ON DATABASE mon_projet TO mon_projet;
#   GRANT CREATE ON DATABASE mon_projet TO mon_projet;
#   \c mon_projet
#   GRANT USAGE, CREATE ON SCHEMA public TO mon_projet;
#
# Convention : DB et user ont le même nom que le projet.
# Le schéma protegr2 sera créé automatiquement par protegR2_setup() à l'étape suivante.


# ------ Étape 6 : Initialiser les utilisateurs et le backend ------------------

# Crée users_auth.rds sur S3 (toujours) ET le schéma protegr2 + tables dans postgres.
protegR2_setup(config_global, pool = pool)

# Créer le pool avant l'appel, puis le fermer :
pool <- pool::dbPool(
  drv      = RPostgres::Postgres(),
  dbname   = config_global$protegR2$db$dbname,
  host     = config_global$protegR2$db$host,
  port     = config_global$protegR2$db$port,
  user     = config_global$protegR2$db$user,
  password = config_global$protegR2$db$password
)
protegR2_setup(config_global, pool = pool)
pool::poolClose(pool)

# ⚠️  Ne pas oublier dans global.R du projet :
#   Créer le pool (pool::dbPool(...)) avec les credentials de config_global$protegR2$db
#
# ⚠️  Ne pas oublier dans server.R du projet :
#   Passer pool = pool à protegR2_server() :
#   protegR2_server(input, output, session, pool = pool)

# Vérifier que les tables ont été créées (mode postgres) :
# DBI::dbGetQuery(pool, "
#   SELECT table_name
#   FROM information_schema.tables
#   WHERE table_schema = 'protegr2'
# ")
#   → doit lister : sessions, user_config, group_permissions, group_members
#
# Vérifier le groupe « super-admin » créé à l'init (membre initial = super_admin) :
# DBI::dbGetQuery(pool, "
#   SELECT * FROM protegr2.group_members WHERE group_name = 'super-admin'
# ")
#   → doit contenir une ligne : ('super-admin', 4)

# Utilisateurs créés par défaut :
#   user1/pass1       → role = user
#   user2/pass2       → role = user
#   admin/pass3       → role = admin
#   super_admin/pass4 → role = super_admin
#   dev/pass5         → role = dev


# ------ Étape 7 : Déploiement sur le VPS (EC2 / Ubuntu) ----------------------

# Se connecter en SSH et cloner le projet depuis GitHub :
#   git clone git@github.com:hugo-lep/mon_projet.git
#
# Configurer les permissions Linux :
#   sudo chown -R ubuntu:shinyusers mon_projet/
#   sudo chmod -R 2770 mon_projet/
#   sudo usermod -aG shinyusers ubuntu
#   sudo usermod -aG shinyusers shiny
#   newgrp shinyusers
#
# Créer un lien symbolique dans shiny-server :
#   cd /srv/shiny-server
#   sudo ln -s ~/mon_projet
#
# Installer les packages (dans le dossier du projet, ouvrir R) :
#   Sys.setenv(GITHUB_PAT = "ghp_...")  # token GitHub pour les packages maison
#   renv::restore()
#
# Configurer l'accès S3 sur le VPS :
#   set_config_s3_location(...)  # même qu'en local
#   set_config_s3_access(...)    # credentials AWS du VPS
#
# Configurer les permissions du cache renv si partagé entre projets :
#   sudo chown -R ubuntu:shinyusers /home/ubuntu/.cache/R/renv
#   sudo chmod -R 2770 /home/ubuntu/.cache/R/renv
#   sudo chmod g+s /home/ubuntu/.cache/R/renv