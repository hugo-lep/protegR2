# Data for all sessions  ---------------------------------------------------------
# * ------ library --------------------------------------------------------
print("global.R")
library(here)
library(readr)
library(shiny)

#database
library(pool)
library(RPostgres)

#tidyverse
#library(tidyr)
#library(purrr)

#library(dplyr)
#library(stringr)

#shiny
library(bslib)
#library(shinyjs)
#library(shinyWidgets)
#perso
library(s3db)
#library(utilsHL)
library(protegR2)

#autre
#library(uuid)
#library(sodium)
#library(cookies)
#library(glue)


addResourcePath("images", "inst/app/www")

sessions <- new.env(parent = emptyenv())

# Pool PostgreSQL — NULL par défaut (modes "none" et "s3").
# En mode "postgres" : remplacer par pool::dbPool(...) ci-dessous.
# server.R passe toujours pool = pool à protegR2_server() — ne pas y toucher.
pool <- NULL

# * ------ AWS connect + load config --------------------------------------
config_s3_location <- read_rds("inst/app/data/config_s3_location.rds")
config_s3_access <- read_rds("inst/app/data/config_s3_access.rds")

s3_connection_HL()
config_global <- s3readRDS_HL(object = "config_files/config_global.rds")


# connecter tunnel SSH: ssh -L 5433:127.0.0.1:5432 hugo@158.69.221.155
pool <- dbPool(
  RPostgres::Postgres(),
  dbname   = config_global$protegR2$db$dbname,
  host     = config_global$protegR2$db$host,
  port     = config_global$protegR2$db$port,
  user     = config_global$protegR2$db$user,
  password = config_global$protegR2$db$password
)

# global.R — créé une seule fois au démarrage de l'app
#pool <- pool::dbPool(
#  drv     = RPostgres::Postgres(),
#  dbname  = Sys.getenv("DB_NAME"),
#  host    = Sys.getenv("DB_HOST"),
#  user    = Sys.getenv("DB_USER"),
#  password = Sys.getenv("DB_PASSWORD"),
#  minSize = 2,   # connexions maintenues en permanence
#  maxSize = 10   # plafond selon tes max_connections Postgres
#)

# Fermeture propre quand l'app s'arrête
#onStop(function() pool::poolClose(pool))

config_global <- s3readRDS_HL(object = "config_files/config_global.rds")

# ── Overrides locaux de config_global ─────────────────────────────────────
# Ces lignes surchargent les valeurs lues depuis S3 sans modifier le fichier S3.
# Toutes sont optionnelles — commenter celles qui ne sont pas utiles.

# ── Thème bs_theme complet (optionnel) ────────────────────────────────────
# Un seul bs_theme portant les deux modes dark/light via data-bs-theme.
# Sans cette ligne, protegR2 utilise theme_avn() comme thème par défaut.
#
# Pourquoi ici et pas dans config_global sur S3 ?
#   Les objets bs_theme contiennent des environnements R internes —
#   ils ne survivent pas à saveRDS() / loadRDS(). On les injecte dans
#   config_global après le chargement S3, en mémoire uniquement.
#
# config_global$protegR2$theme <- theme_avn()   # thème par défaut du package
#
# Pour personnaliser : modifier R/theme_avn.R ou passer ton propre bs_theme() :
# config_global$protegR2$theme <- bslib::bs_theme(version = 5, primary = "#...")
#   |> bslib::bs_add_rules("[data-bs-theme='dark']  { --bs-body-bg: #222; }")
#   |> bslib::bs_add_rules("[data-bs-theme='light'] { --bs-body-bg: #fff; }")

# ── Test local : simuler un host restreint ─────────────────────────────────
# Décommenter pour tester le contrôle d'accès dev_access en local (127.0.0.1).
# En production, c'est l'URL réelle du navigateur qui est utilisée.
# NE JAMAIS laisser décommenté sur le serveur.
# config_global$protegR2$security$override_host <- "pascan-dev.avnumbers.ca"
