# ══════════════════════════════════════════════════════════════════════════════
# 01_protegR2_start.R  —  MODE : none
# ══════════════════════════════════════════════════════════════════════════════
#
# ⚠️  EN COURS DE DÉVELOPPEMENT — CE MODE N'A JAMAIS ÉTÉ TESTÉ.
#     Ne pas l'utiliser en production. Squelette fourni pour poser la structure.
#
# Ce fichier est copié par protegR2_init(mode = "none") vers le projet, sous le
# nom 01_protegR2_start.R. Il configure un projet SANS aucune dépendance à S3.
#
# Objectif du mode "none" :
#   - AUCUN accès S3 (pas de bucket, pas de credentials, pas de users_auth.rds sur S3)
#   - Les utilisateurs sont créés dans un fichier LOCAL du projet :
#     inst/app/data/ (là où on met les infos relatives au projet).
#   - Permet de copier un projet sur un serveur qui n'accepte PAS de stockage permanent
#     (ou pour lequel on ne veut pas de dépendance cloud).
#
# Pour un projet "s3"        → protegR2_init(mode = "s3")
# Pour un projet "postgres"  → protegR2_init(mode = "postgres")
#
# ══════════════════════════════════════════════════════════════════════════════


# ------ Étape 1 : Copier les fichiers du package dans le projet ---------------

library(protegR2)

# Copie les fichiers de base dans le projet (ui.R, server.R, global.R, R/, www/)
# conventions = TRUE copie les contrats pour packages consommateurs vers inst/conventions/
protegR2_init_project(background = TRUE, app = TRUE, R_files = TRUE, conventions = TRUE)

# Copie le template de navigation — choisir parmi :
# "sidebar" | "navbar" | "fluid" | "fillable" | "fixed" | "sidebarHL"
protegR2_init_layout("fluid")


# ------ Étape 2 : Installer les packages --------------------------------------

# Packages CRAN — note : PAS de s3db ni de dépendances cloud.
renv::install(c("here", "shiny", "tidyr", "purrr", "readr",
                "dplyr", "shinyWidgets", "uuid", "stringr",
                "sodium", "cookies", "shinyjs", "glue"))

# Packages maison — dépendances réduites (pas s3db)
# renv::install(c("hugo-lep/protegR2@dev", "hugo-lep/utilsHL"))


# ------ Étape 3 : Aucune configuration S3 (voulu en mode none) ----------------
#
# ⚠️ Pas de set_config_s3_location / set_config_s3_access ici.
#    Le mode none ne doit avoir AUCUNE dépendance à S3.


# ------ Étape 4 : Définir config_global ---------------------------------------

config_global <- list(

  protegR2 = list(

    # ── Connexion & cookie ──────────────────────────────────────────────────
    dns         = "https://mon-app.example.com",  # URL publique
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

    theme = list(
      bootswatch = "darkly",
      primary    = "#3c8dbc"
    ),

    light_dark = TRUE,

    ga_id = NULL,

    # ── Sécurité ────────────────────────────────────────────────────────────
    security = list(
      token_check_interval_s = 45,
      cookie_throttle_ms     = 240000,
      max_login_attempts     = 5,
      lockout_duration_s     = 30,
      restricted_hosts       = NULL,
      override_host          = NULL
    ),

    # ── Page de login ───────────────────────────────────────────────────────
    login = list(
      background_img = "/images/background.png",
      welcome_text   = NULL,
      logo_url       = NULL,
      card_width_px  = 420
    ),

    # ── Backend config utilisateur ───────────────────────────────────────────
    # MODE "none" : pas de config par utilisateur (app simple, tous identiques sauf rôle).
    user_config_backend = "none",

    # ── Permissions granulaires ─────────────────────────────────────────────
    # En mode none, les permissions granulaires ne sont PAS supportées
    # (elles nécessitent un backend s3/postgres pour persister les overrides).
    user_permissions = FALSE

  )

  # ── Autres packages ─────────────────────────────────────────────────────────
  # ,
  # stocktools = list(
  #   option  = TRUE
  # )
)

# Enregistrement dans un fichier LOCAL du projet (pas sur S3).
# Emplacement : inst/app/data/ — là où on met les infos relatives au projet.
if (!dir.exists("inst/app/data")) dir.create("inst/app/data", recursive = TRUE)
saveRDS(config_global, file = file.path("inst", "app", "data", "config_global.rds"))
message("✅ config_global enregistré dans inst/app/data/ (mode none, aucun S3).")


# ------ Étape 5 : Créer les utilisateurs locaux (inst/app/data/) ---------------
#
# ⚠️ À DÉVELOPPER — ce mode n'a jamais été testé.
#
# En mode none, les utilisateurs sont créés dans un fichier LOCAL du projet :
#   inst/app/data/users_auth.rds
#
# Idée de structure (à compléter) :
#   users_auth <- data.frame(
#     userID           = 1:2,
#     username         = c("admin", "user1"),
#     hash_password    = c(sodium::password_store("pass3"), sodium::password_store("pass1")),
#     role             = c("admin", "user"),
#     created_by       = rep("protegR2_init_none", 2),
#     inactivity_delay = rep(5, 2),
#     active           = TRUE,
#     expire_date      = as.Date(NA),
#     dev_access       = c(FALSE, FALSE)
#   )
#   saveRDS(users_auth, file.path("inst", "app", "data", "users_auth.rds"))
#
# Il faudra une fonction dédiée (ex. protegR2_init_users_none()) et adapter le
# package pour lire users_auth depuis ce fichier local au lieu de S3.


# ------ Étape 6 : Initialiser le backend (none) -------------------------------
#
# ⚠️ À DÉVELOPPER — à adapter pour qu'il ne touche JAMAIS S3.
# protegR2_setup(config_global)  # actuellement écrit users_auth sur S3 → à revoir pour none


# ------ Étape 7 : Déploiement sur le VPS ---------------------------------------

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
#   Sys.setenv(GITHUB_PAT = "ghp_...")
#   renv::restore()
#
# ⚠️ En mode none : AUCUNE configuration S3 à faire sur le VPS.