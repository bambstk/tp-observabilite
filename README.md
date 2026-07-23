# TP — Observability Stack Azure

> **Prérequis** : TP Terraform complété (App Service, Function App, Storage Account déployés).
> **Format** : groupes de 3-4 personnes — chaque groupe surveille sa propre infra.
> **Durée** : 6h

| Étape | Contenu | Durée |
|---|---|---|
| 0 | Déployer le code (App Service + Function App) | 30 min |
| 1 | Module `observability` (Log Analytics + App Insights + Alertes) | 2h |
| 2 | Câbler dans main.tf + apply | 30 min |
| 3 | Dashboards Azure Monitor Workbooks | 1h |
| 4 | War Room — incidents en direct | 1h |
| 5 | Post-mortem + présentation | 30 min |

---

## Contexte

Ton infra tourne en "production". Mais comment savoir si elle se porte bien ?

Imagine : il est 3h du matin, une alerte te réveille. L'app ne répond plus. Est-ce que c'est l'App Service qui crashe ? La Function App qui boucle ? Le Storage Account qui est saturé ? Sans observabilité, tu navigues à l'aveugle — tu ouvres le portail Azure, tu cherches des logs éparpillés dans 5 resources différentes, et pendant ce temps les utilisateurs voient des erreurs.

L'observabilité, c'est construire **avant** l'incident la visibilité dont tu auras besoin **pendant** l'incident. C'est un principe fondamental du SRE (Site Reliability Engineering) : on ne peut pas fiabiliser ce qu'on ne mesure pas.

Tu vas instrumenter ton infra avec un stack complet, déployé entièrement via Terraform. En fin de journée, le formateur déclenchera des incidents. Ton groupe devra les détecter, diagnostiquer et rédiger un post-mortem.

---

## Architecture cible

```
App Service + Function App + Storage Account
        │
        ▼ Diagnostic Settings (logs + métriques)
┌───────────────────────────┐
│  Log Analytics Workspace  │ ◄── source de vérité centralisée
└───────────────────────────┘
        │
        ├──► Application Insights  (traces, exceptions, perf)
        ├──► Azure Monitor Alerts  → Action Group → email
        └──► Monitor Workbooks     (dashboards)
```

---

## Étape 0 — Déployer le code *(30 min)*

Le dossier `app/` contient une application Flask avec des routes pensées pour le monitoring :

| Route | Comportement | Utilité |
|---|---|---|
| `GET /` | 200 Hello World | trafic nominal |
| `GET /health` | 200 JSON | health check |
| `GET /error` | 500 erreur | déclencher les alertes Http5xx |
| `GET /slow` | 200 après 3s | déclencher l'alerte temps de réponse |
| `GET /crash` | exception Python | tester Application Insights exceptions |
| `GET /metrics` | métriques Prometheus | scrapé par la VM Prometheus (`observability-prometheus.tf`) — inclut `log_erreurs_total`, incrémenté à chaque log ERROR/CRITICAL (`/error`, `/crash`) |

> `/metrics` alimente la partie "monitoring étendu" (Azure Monitor managed Prometheus + Grafana) — les mêmes commandes de guerre `/error` et `/crash` de l'étape 4 déclenchent à la fois l'alerte Application Insights **et** l'alerte Prometheus, pas besoin d'un scénario d'incident séparé.

### Déployer sur l'App Service

avant le déploiement faut bien que toute l'archi terraform soit en place, bien apply comme il faut.
```bash
cd tp-observability/app

# az webapp up zippe et déploie en une seule commande — préfère-la à
# `az webapp deployment source config-zip` (dépréciée), qui a en plus déjà
# produit un zip mal structuré en pratique (app.py pas à la racine du zip).
az webapp up \
  --name app-<mon-blaze-en-gros>-tf \
  --resource-group <mon-rg-en-gros> \
  --runtime "PYTHON:3.11"

# mais ton IA est ancienne mon vieux, sur la doc ça précise que az webapp up est dépreciée et ça conseille d'utiliser az webapp deploy à la place (aucune trace de az webapp deployment, ça a du être supprimé)
```
Donc on en suivant la [doc de az webapp deploy](https://learn.microsoft.com/en-us/cli/azure/webapp?view=azure-cli-latest#az-webapp-deploy), on déploie comme ça :  
```bash
az webapp config appsettings set --name app-buambinho-tf-dvlp --resource-group lzniberRG --settings SCM_DO_BUILD_DURING_DEPLOYMENT=true
# ça c'est pour que ça build auto depuis le zip
az webapp deploy --name app-buambinho-tf-dvlp --resource-group lzniberRG --src-path .\app\app.zip

```


> ⚠️ Azure fait le `pip install -r requirements.txt` automatiquement à la réception du zip (via Oryx). Le premier déploiement peut prendre 5-10 min.

> ⚠️ **Ne configure jamais de startup command manuel du type `gunicorn --bind=0.0.0.0:8000 app:app`** en cas de 404 — c'est une fausse bonne idée qui casse le déploiement autrement. Quand Oryx build l'app, le code réel est servi depuis `/tmp/<uid>` (pas `/home/site/wwwroot`, qui ne contient qu'un `output.tar.zst` compressé) ; la détection Flask automatique d'Azure sait gérer cette extraction, mais une commande de démarrage personnalisée la court-circuite entièrement et cherche `app.py` au mauvais endroit — d'où `ModuleNotFoundError: No module named 'app'`. Testé et confirmé en conditions réelles. Si l'app répond 404 ou 503 après déploiement, attends plutôt la fin du build (`az webapp log tail --name <app> --resource-group <rg>`) et vérifie qu'aucun startup command n'est déjà configuré (`az webapp config show --query appCommandLine`) ; si un est déjà là, vide-le : `az webapp config set --name <app> --resource-group <rg> --startup-file ""`.  

j'ai aucune idée de ce que ça veut dire tout ça (au dessus)

Vérifie que ça tourne :
```bash
curl https://<ton-app>.azurewebsites.net/health
# → {"status": "ok"}
```

### Activer le Health Check Azure sur les modules Terraform

> 💼 **En production** : une instance de l'App Service peut se retrouver dans un état zombie — elle répond aux pings TCP mais l'application ne fonctionne plus. Sans health check, Azure continue d'envoyer du trafic vers cette instance cassée, et une requête sur N échoue silencieusement. Avec `health_check_path`, Azure détecte l'instance malade en 10 min et la retire du load balancer automatiquement, sans intervention humaine.

Branche le health check dans tes modules Terraform :

**`modules/app-service/main.tf`** — dans le bloc `site_config` de `azurerm_linux_web_app` :

```hcl
site_config {
  # ... config existante ...

  health_check_path                 = "/health"        # route Flask existante
  health_check_eviction_time_in_min = 10
}
```

**`modules/function-app/main.tf`** — dans le bloc `site_config` de `azurerm_linux_function_app` :

```hcl
site_config {
  # ... config existante ...

  health_check_path                 = "/api/http_trigger"   # la Function App n'a pas /health
  health_check_eviction_time_in_min = 10
}
```

Expose aussi `default_hostname` en output dans chaque module (il sera utilisé par le module observability) :

Dans `modules/app-service/outputs.tf` :
```hcl
output "default_hostname" {
  value = azurerm_linux_web_app.app.default_hostname
}
```

Dans `modules/function-app/outputs.tf` :
```hcl
output "default_hostname" {
  value = azurerm_linux_function_app.func.default_hostname
}
```

Lance `terraform apply` pour mettre à jour les ressources.

### Déployer sur la Function App

```bash
cd tp-observability/function

# Installer Azure Functions Core Tools si pas déjà fait
npm install -g azure-functions-core-tools@4

# Déployer
func azure functionapp publish <nom-de-ta-function-app>
```

Vérifie :
```bash
curl "https://<ta-function>.azurewebsites.net/api/http_trigger?name=Simplon"
# → Hello, Simplon! La Function App fonctionne.
```

---

## Étape 1 — Module `observability` *(2h)*

Crée `terraform/modules/observability/` dans ton repo.

### variables.tf

```hcl
variable "owner"               { type = string }
variable "resource_group_name" { type = string }
variable "location"            { type = string }
variable "tags"                { type = map(string) }

variable "app_service_id"     { type = string }
variable "function_app_id"    { type = string }
variable "storage_account_id" { type = string }

variable "app_service_url"    { type = string }  # ex: "https://app-xxx.azurewebsites.net"
variable "function_app_url"   { type = string }  # ex: "https://func-xxx.azurewebsites.net"

variable "alert_email"        { type = string }
```

### main.tf — à compléter

---

#### TODO (1/5) — Log Analytics Workspace

> 💼 **En production** : lors d'un incident, les logs sont éparpillés entre l'App Service, la Function App, le Storage Account... Sans centralisation, tu passes 30 min à chercher et à corréler à la main. Le Log Analytics Workspace (LAW) est l'entonnoir unique : toutes les ressources y envoient leurs logs et métriques, et tu interroges tout avec un seul langage de requête (KQL). C'est la base de toute l'observabilité Azure.

```hcl
# resource "azurerm_log_analytics_workspace" "law" {
#   name                = "law-${var.owner}-tf"
#   resource_group_name = ???
#   location            = ???
#   sku                 = "PerGB2018"
#   retention_in_days   = 30
#   tags                = ???
# }
```

Documentation : https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/log_analytics_workspace

---

#### TODO (2/5) — Application Insights

> 💼 **En production** : un utilisateur appelle pour dire "votre app est lente depuis ce matin". Sans APM (Application Performance Monitoring), tu ne sais pas quelle route est lente, si c'est un appel vers le Storage qui traîne, ou une exception qui se répète. Application Insights instrumente ton code et donne : le temps de réponse route par route, les exceptions avec stack trace complète, les appels vers les dépendances (Storage, APIs externes) et leur latence. C'est la différence entre "quelque chose est cassé" et "la route /api/orders appelle le Storage Account et attend 8 secondes à chaque fois".

Crée **deux** Application Insights : un pour l'App Service, un pour la Function App.

```hcl
# resource "azurerm_application_insights" "app" {
#   name                = "appi-app-${var.owner}-tf"
#   resource_group_name = ???
#   location            = ???
#   workspace_id        = ???   # ID du Log Analytics Workspace
#   application_type    = "web"
#   tags                = ???
# }

# resource "azurerm_application_insights" "func" {
#   name                = "appi-func-${var.owner}-tf"
#   ...
# }
```

> 💡 Le champ `workspace_id` lie Application Insights au Log Analytics Workspace (mode "workspace-based"). Sans lui, les données restent isolées dans Application Insights et tu ne peux pas les croiser avec les logs système dans le LAW.

Documentation : https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/application_insights

---

#### TODO (3/5) — Diagnostic Settings

> 💼 **En production** : le Storage Account retourne des erreurs 503. Est-ce un problème de quota, de réseau, de configuration ? Sans Diagnostic Settings, les métriques de chaque ressource restent locales à cette ressource. Avec, elles arrivent toutes dans le LAW et tu peux écrire une requête KQL qui corrèle les erreurs du Storage avec les pics de requêtes de l'App Service pour voir si c'est l'app qui sature le storage.

Envoie les logs et métriques vers le Log Analytics Workspace pour **chaque** ressource.

```hcl
# resource "azurerm_monitor_diagnostic_setting" "app_service" {
#   name                       = "diag-app-${var.owner}"
#   target_resource_id         = var.app_service_id
#   log_analytics_workspace_id = ???
#
#   metric {
#     category = "AllMetrics"
#   }
# }

# Faire la même chose pour function_app_id
# et pour "${var.storage_account_id}/blobServices/default" (storage blob)
```

> ⚠️ Pour le Storage Account, le `target_resource_id` cible le sous-service blob :
> `"${var.storage_account_id}/blobServices/default"`

Documentation : https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/monitor_diagnostic_setting

---

#### TODO (4/5) — Availability Tests

> 💼 **En production** : ton équipe reçoit des signalements d'utilisateurs en Belgique "l'app ne répond pas". Depuis ton bureau à Paris, tout fonctionne. Sans availability test multi-région, tu ne détectes jamais ce type de problème — il faut qu'un utilisateur se plaigne. L'availability test pinge `/health` depuis 3 régions Azure différentes toutes les 5 minutes. Si 2 régions échouent, tu reçois une alerte Critical. Tu sais immédiatement que le problème est géographique (CDN, routing réseau) et non applicatif.
>
> C'est aussi la différence avec le `health_check_path` vu à l'étape 0 : le health check surveille les **instances internes** (est-ce que l'instance répond dans le cluster ?), l'availability test surveille la **joignabilité depuis internet** (est-ce que l'app est accessible pour un utilisateur réel ?).

```hcl
# resource "azurerm_application_insights_standard_availability_test" "app_health" {
#   name                    = "avail-app-${var.owner}"
#   resource_group_name     = ???
#   location                = ???
#   application_insights_id = azurerm_application_insights.app.id
#   geo_locations           = ["emea-fr-pra-edge", "emea-nl-ams-azr", "emea-gb-db3-azr"]
#   frequency               = 300   # toutes les 5 minutes
#   timeout                 = 30
#   tags                    = ???
#
#   request {
#     url = "${var.app_service_url}/health"
#   }
#
#   validation_rules {
#     expected_status_code = 200
#   }
# }

# Faire la même chose pour var.function_app_url (route /api/http_trigger)
```

Ajoute ensuite une alerte sur le résultat de l'availability test :

```hcl
# resource "azurerm_monitor_metric_alert" "app_availability" {
#   name                = "alert-avail-app-${var.owner}"
#   resource_group_name = ???
#   scopes              = [
#     azurerm_application_insights_standard_availability_test.app_health.id,
#     azurerm_application_insights.app.id
#   ]
#   severity    = 0        # Critical
#   frequency   = "PT1M"
#   window_size = "PT5M"
#
#   application_insights_web_test_location_availability_criteria {
#     web_test_id           = azurerm_application_insights_standard_availability_test.app_health.id
#     component_id          = azurerm_application_insights.app.id
#     failed_location_count = 2   # alerte si 2 régions sur 3 échouent
#   }
#
#   action {
#     action_group_id = azurerm_monitor_action_group.team.id
#   }
# }
```

> ⚠️ L'alerte sur un availability test utilise `application_insights_web_test_location_availability_criteria` à la place de `criteria` — syntaxe différente des alertes métriques classiques.

Documentation : https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/application_insights_standard_availability_test

---

#### TODO (5/5) — Action Group + Alertes métriques

> 💼 **En production** : personne ne regarde les dashboards en permanence. Les alertes sont le garde-fou automatique entre un incident silencieux et une détection rapide. Sans alerte, tu découvres les problèmes quand des utilisateurs ouvrent des tickets de support — souvent 30 min à 1h après le début de l'incident. L'Action Group définit **qui** est notifié et **comment** (email, SMS, webhook PagerDuty...). Les alertes métriques définissent **quand** déclencher. Ensemble, ils constituent la première ligne de réponse à un incident.

Un Action Group définit qui est notifié quand une alerte se déclenche.

```hcl
# resource "azurerm_monitor_action_group" "team" {
#   name                = "ag-${var.owner}-tf"
#   resource_group_name = ???
#   short_name          = "team"
#
#   email_receiver {
#     name          = "equipe"
#     email_address = var.alert_email
#   }
# }
```

Crée **au minimum 2 alertes métriques**. Choisis dans cette liste et **justifie tes seuils** :

| Ressource | Métrique | Suggestion | Pourquoi ce seuil ? |
|---|---|---|---|
| App Service | `CpuPercentage` | > 80% sur 5 min | Au-delà, l'app ralentit et les requêtes s'accumulent |
| App Service | `Http5xx` | > 5 en 1 min | Des erreurs ponctuelles sont normales, une rafale ne l'est pas |
| App Service | `AverageResponseTime` | > 2 secondes | Au-delà de 2s, l'UX se dégrade et les utilisateurs abandonnent |
| Function App | `FunctionExecutionCount` | = 0 sur 10 min | Si la Function n'est jamais appelée, soit c'est down, soit le trigger est cassé |
| Storage Account | `Availability` | < 99.9% | En dessous de 99.9%, les SLAs Microsoft sont en jeu |

```hcl
# resource "azurerm_monitor_metric_alert" "http5xx" {
#   name                = "alert-http5xx-${var.owner}"
#   resource_group_name = ???
#   scopes              = [var.app_service_id]
#   severity            = 1        # 0=Critical 1=Error 2=Warning
#   frequency           = "PT1M"   # évaluation toutes les 1 min
#   window_size         = "PT5M"   # fenêtre d'observation : 5 min
#
#   criteria {
#     metric_namespace = "Microsoft.Web/sites"
#     metric_name      = "Http5xx"
#     aggregation      = "Total"
#     operator         = "GreaterThan"
#     threshold        = ???
#   }
#
#   action {
#     action_group_id = azurerm_monitor_action_group.team.id
#   }
# }
```

Documentation : https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/monitor_metric_alert

---

### outputs.tf

```hcl
output "law_id" {
  value = azurerm_log_analytics_workspace.law.id
}

output "app_insights_connection_string" {
  value     = azurerm_application_insights.app.connection_string
  sensitive = true
}

output "func_insights_connection_string" {
  value     = azurerm_application_insights.func.connection_string
  sensitive = true
}
```

---

## Étape 2 — Câbler dans main.tf *(30 min)*

Dans `terraform/main.tf` :

```hcl
module "observability" {
  source = "./modules/observability"

  owner               = var.owner
  resource_group_name = data.azurerm_resource_group.rg.name
  location            = data.azurerm_resource_group.rg.location
  tags                = local.tags

  app_service_id     = module.app_service.app_service_id
  function_app_id    = module.function_app.function_app_id
  storage_account_id = module.storage.storage_account_id

  app_service_url  = "https://${module.app_service.default_hostname}"
  function_app_url = "https://${module.function_app.default_hostname}"

  alert_email = "ton.email@example.com"
}
```

Ensuite, lier Application Insights à l'App Service et à la Function App via leurs app settings.

**Dans `modules/app-service/variables.tf`**, ajouter :
```hcl
variable "app_insights_connection_string" {
  type      = string
  sensitive = true
}
```

**Dans `modules/app-service/main.tf`**, dans le bloc `azurerm_linux_web_app` :
```hcl
app_settings = merge(var.app_settings, {
  "APPLICATIONINSIGHTS_CONNECTION_STRING"      = var.app_insights_connection_string
  "ApplicationInsightsAgent_EXTENSION_VERSION" = "~3"
})
```

**Dans `modules/function-app/variables.tf`**, même ajout, et dans `azurerm_linux_function_app` :
```hcl
app_settings = merge(var.app_settings, {
  "APPLICATIONINSIGHTS_CONNECTION_STRING" = var.app_insights_connection_string
})
```

**Dans `terraform/main.tf`**, passer les connection strings :
```hcl
module "app_service" {
  # ... config existante ...
  app_insights_connection_string = module.observability.app_insights_connection_string
}

module "function_app" {
  # ... config existante ...
  app_insights_connection_string = module.observability.func_insights_connection_string
}
```

> ⚠️ Terraform gère les dépendances automatiquement grâce aux références entre modules — pas besoin de `depends_on`.

Lance `terraform apply` et vérifie dans le portail que les Diagnostic Settings apparaissent sur chaque ressource.

---

## Étape 3 — Dashboards avec Azure Monitor Workbooks *(1h)*

> 💼 **En production** : pendant un incident, le stress et la fatigue font perdre un temps précieux à écrire des requêtes KQL depuis zéro. Un workbook pre-builté te donne les informations critiques en 30 secondes. C'est aussi l'outil de communication vers les managers et les clients : un dashboard clair montre l'état en temps réel sans qu'ils aient besoin d'accéder à Azure.

Les **Workbooks** sont des dashboards natifs Azure, gratuits, sans déploiement.

Dans le portail : **Azure Monitor > Workbooks > + Nouveau**

Crée un workbook avec les panels suivants :

**Panel 1 — CPU App Service (courbe temporelle)**
```kusto
AzureMetrics
| where ResourceId contains "<nom-de-ton-app-service>"
| where MetricName == "CpuPercentage"
| summarize avg(Average) by bin(TimeGenerated, 5m)
| render timechart
```

**Panel 2 — Erreurs HTTP 5xx**
```kusto
AzureMetrics
| where MetricName == "Http5xx"
| where Total > 0
| summarize sum(Total) by bin(TimeGenerated, 1m)
| render barchart
```

**Panel 3 — Exécutions Function App**
```kusto
AzureMetrics
| where MetricName == "FunctionExecutionCount"
| summarize sum(Total) by bin(TimeGenerated, 5m)
| render timechart
```

**Panel 4 — libre**
Ton groupe choisit une métrique pertinente et justifie son choix lors de la présentation.

> 💡 Pour découvrir les métriques disponibles dans ton LAW :
> `AzureMetrics | distinct MetricName | sort by MetricName asc`

Sauvegarde le workbook dans ton Resource Group.

---

## Étape 4 — War Room 🚨 *(1h)*

Le formateur va déclencher **2 incidents** sur les infras en production. Pour chaque incident :

**Pendant l'incident :**
1. Ton alerte s'est-elle déclenchée ? Dans quel délai ?
2. Que montrent tes dashboards ?
3. Quelle est la cause probable ?

**Après l'incident — Post-mortem (10 lignes max) :**

| Champ | Contenu |
|---|---|
| Quoi | Description de l'incident |
| Quand | Heure de début / détection / résolution |
| Impact | Ce qui était affecté |
| Cause | Racine du problème |
| Fix | Ce qui a été fait pour corriger |
| Action | Comment éviter que ça se reproduise |

<details>
<summary>🔒 Incidents possibles — réservé formateur</summary>

- **Erreurs 5xx** : `hey -n 500 -c 10 https://<app>/error` (ou `for i in $(seq 1 100); do curl -s https://<app>/error > /dev/null; done`)
- **Lenteur** : `hey -n 50 -c 5 https://<app>/slow` (ou `for i in $(seq 1 10); do curl -s https://<app>/slow > /dev/null; done`)
- **Crash applicatif** : `curl https://<app>/crash` répété → exceptions dans Application Insights
- **Health check mort** : modifier `health_check_path = "/health-dead"` via le portail (App Service > Configuration) → availability test échoue depuis les 3 régions → alerte Critical
- **Silence Function App** : couper les Diagnostic Settings d'un groupe via le portail
- **App Service down** : suspendre l'App Service (scale to 0) via le portail → availability test tombe immédiatement

</details>

---

## Étape 5 — Présentation *(30 min)*

Chaque groupe présente en 5 min :
- Architecture de son stack d'observabilité
- Justification des seuils d'alerte choisis
- Dashboard et ce qu'il montre
- Ce qui a été détecté pendant la war room et le post-mortem

---

## Livrables

- Module `observability` complet — `terraform plan` propre, `terraform apply` réussi
- Minimum 2 alertes avec seuils justifiés
- Workbook Azure Monitor avec 4 panels (3 obligatoires + 1 libre)
- Post-mortem de l'incident détecté

---

## Critères de performance

| Critère | Attendu |
|---|---|
| IaC | 100% des ressources observabilité en Terraform |
| Couverture | App Service + Function App + Storage instrumentés |
| Alertes | Seuils cohérents avec la charge réelle, justifiés à l'oral |
| Dashboard | Lisible par quelqu'un qui ne connaît pas l'infra |
| Réactivité | Incident détecté en moins de 10 minutes |
| Post-mortem | Cause racine identifiée et action corrective proposée |
