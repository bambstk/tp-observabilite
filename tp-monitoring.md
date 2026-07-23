# TP Monitoring & Observabilité Étendue — 100% Azure (Application Insights + Prometheus managé + Grafana managé)

**Durée estimée :** 2 jours (14h)
**Niveau :** Intermédiaire → avancé sur la partie Prometheus managé (voir encadré de risque plus bas)
**Effectif :** 12 apprenants — **3 équipes de 4**, un seul parcours pour tout le monde (pas de comparaison A/B cette fois)

**Prérequis :** avoir terminé le TP Terraform (notions de modules, resource group pré-assigné, remote state). **Aucun prérequis Docker** — ce TP déploie directement sur Azure App Service, sans conteneur.

> ⚠️ **Point de vigilance** : la partie "Prometheus managé sur une app qui n'est pas dans AKS" est une intégration Azure récente, avec plusieurs pièges classiques (version de Prometheus précise requise, délai de propagation RBAC de ~30 min après l'attribution des rôles, configuration manuelle du `remote_write`). Ce n'est pas encore le combo "on coche une case et ça marche" que ça deviendra une fois le module Kubernetes en place. **Si votre équipe bloque dessus en fin de Jour 2**, vous pouvez vous rabattre sur un dashboard Application Insights seul pour votre restitution, avec l'alerte scheduled-query uniquement — ce n'est pas éliminatoire, mais documentez précisément où vous avez bloqué et ce que vous avez essayé, ça compte dans l'évaluation.

---

## Avant de commencer — Comprendre les outils utilisés

**Le monitoring**, c'est mesurer en continu l'état d'une application en production. **L'observabilité étendue**, dans ce TP, veut dire combiner deux signaux complémentaires dans un seul tableau de bord : les **traces applicatives** (chaque requête HTTP, sa durée, son code retour — remontées par Application Insights) et les **métriques métier custom** (le nombre d'erreurs détectées dans vos logs, remonté via Prometheus).

**Application Insights** collecte automatiquement la télémétrie HTTP de votre app et la stocke dans un **Log Analytics Workspace**, interrogeable en **KQL**.

**Prometheus** est le standard ouvert pour les métriques applicatives. Votre app expose un endpoint `/metrics` ; un serveur Prometheus vient le scraper.

**Azure Monitor managed service for Prometheus** est la version managée par Azure du stockage Prometheus : au lieu de garder vos métriques sur un serveur Prometheus que vous devez maintenir, vous les renvoyez ("remote write") vers un **Azure Monitor Workspace**, interrogeable en **PromQL**. Hors AKS, il faut un petit serveur Prometheus qui scrape votre app et relaie ("remote-write") vers ce workspace — c'est la partie la plus manuelle de ce TP.

**Azure Managed Grafana** va se brancher sur les deux à la fois : une source de données "Azure Monitor Logs" (KQL, pour Application Insights) et une source "Azure Monitor Workspace" (PromQL, pour Prometheus managé) — un seul dashboard, deux langages de requête, deux signaux.

---

## Contexte du TP

Vous êtes toujours l'équipe DevSecOps de **NexaCloud**. L'application log-analyser (API Flask) est désormais déployée sur **Azure App Service** via Terraform — vous reprenez exactement le pattern du TP Terraform (module `app-service`, resource group pré-assigné, remote state). Le client grand compte étend son exigence :

> *"On veut à la fois voir si l'application répond bien (temps de réponse, erreurs HTTP) ET suivre nos propres indicateurs métier (nombre d'erreurs dans les logs), le tout dans un seul tableau de bord, sans rien héberger nous-mêmes."*

**Organisation : 3 équipes de 4, un environnement Azure par équipe.**

| Équipe | Effectif | Resource Group Azure |
|---|---|---|
| Équipe 1 | 4 | `rg-monitoring-groupe1` |
| Équipe 2 | 4 | `rg-monitoring-groupe2` |
| Équipe 3 | 4 | `rg-monitoring-groupe3` |

Le resource group est pré-créé par le formateur (même principe que le TP Terraform et le TP monitoring précédent : vous restez cantonnés à votre RG, vous ne pouvez pas toucher aux ressources des deux autres équipes). À l'intérieur de l'équipe, répartissez-vous le travail en deux binômes qui avancent en parallèle sur le même repo et le même state Terraform partagé :

- **Binôme 1** : App Service + Application Insights (Jour 1 matin)
- **Binôme 2** : Azure Monitor Workspace + VM Prometheus (Jour 1 après-midi)

Vous vous retrouvez à 4 pour construire le dashboard Grafana commun et les alertes (Jour 2).

---

## Architecture cible

### Point de départ (avant même Application Insights)

![Architecture de départ héritée du TP Terraform](architecture-point-de-depart.svg)

C'est l'état hérité du TP Terraform précédent : quatre services PaaS publics et indépendants (Storage Account, App Service, Function App, Container Instance) et un VNet à deux subnets qui n'est branché sur rien — un exercice réseau à part. Ce VNet n'est pas jeté pour autant : c'est lui qui accueillera, à l'étape 4, un troisième subnet dédié pour la VM Prometheus.

### Progression de ce TP

![Architecture avant/après l'ajout du monitoring Prometheus managé](architecture-avant-apres.svg)

Ce schéma montre volontairement les deux états : **avant** (Jour 1, étapes 1 à 3), l'App Service et Application Insights forment une chaîne 100% PaaS — aucun VNet, aucun subnet, rien à réseauter. **Après** (fin du TP), la VM Prometheus est la **seule ressource qui introduit du réseau classique** (VNet, subnet dédié, NSG, IP publique) dans une architecture par ailleurs entièrement managée. C'est précisément ce contraste qui motive la question de restitution de l'étape 9 : sur AKS, cette brique réseau disparaît complètement (l'addon gère tout en interne au cluster).

Résumé textuel du flux complet :

```
[App Service] --/metrics (HTTPS)--> [VM Prometheus, subnet dédié] --remote_write--> [Azure Monitor Workspace]
      |                                                                                      |
      | télémétrie OpenTelemetry                                                            | PromQL
      v                                                                                      v
[Application Insights] --stocke--> [Log Analytics Workspace] --KQL--> [Azure Managed Grafana] <-+
      |                                                                       |
      | scheduled query                                    Prometheus rule group
      v                                                                       v
                              [Action Group] --email--> vous
```

---

## Structure de rendu attendue

```
TP-Monitoring-Etendu/
├── terraform/
│   ├── backend.tf
│   ├── providers.tf
│   ├── variables.tf
│   ├── main.tf              <- App Service + App Insights + Monitor Workspace + VM Prometheus + rôles + alertes
│   └── outputs.tf
├── app/                      <- copie de l'app log-analyser, instrumentée (App Insights + prometheus-flask-exporter)
├── prometheus/prometheus.yml <- config remote_write (générée à l'étape 5)
└── captures/                 <- dashboard Grafana, alertes déclenchées
```

---

## Jour 1 — Déploiement Azure et double instrumentation

### Étape 0 — Récupérer les accès de l'équipe (15 min)

Demandez au formateur :
- Le nom de votre resource group : `rg-monitoring-groupe1`, `2` ou `3`
- La clé de state Terraform partagée : `monitoring-etendu-groupe<N>.tfstate`
- Confirmation de votre rôle Contributor sur ce RG

**Pourquoi le RG est pré-créé et pas créé par vous** : dans un abonnement partagé par toute la promotion, vous ne recevez que des droits Contributor cantonnés à votre propre RG — vous ne pouvez pas toucher aux ressources des deux autres équipes, exactement comme pour le TP Terraform précédent.

**Un seul repo Git par équipe.** Les 4 membres de l'équipe travaillent sur le **même repo** et le **même state Terraform** — pas un repo par personne. Dans `terraform/backend.tf` :

```hcl
terraform {
  backend "azurerm" {
    resource_group_name  = "rg-tfstate-formation"
    storage_account_name = "ststateformationdevops"
    container_name        = "tfstate"
    key                    = "monitoring-etendu-groupe1.tfstate"  # remplacez par VOTRE clé, donnée par le formateur
  }
}
```

⚠️ Le storage account et le container sont **partagés par toute la promotion** — seule la `key` isole le state de votre équipe des deux autres. Vérifiez-la à deux fois avant le premier `terraform init` : si vous reprenez la clé d'une autre équipe par erreur, vous risquez d'écraser ou de verrouiller son state.

**Coordination Binôme 1 / Binôme 2 sur le state partagé.** Le backend `azurerm` verrouille le state pendant chaque `terraform apply` — si les deux binômes lancent un apply en même temps, le deuxième reste bloqué en attente du lock (il ne plante pas, mais il attend). En pratique : un seul binôme applique à la fois, `git push` son travail une fois fait, l'autre binôme fait `git pull` avant d'enchaîner. C'est pour ça que le découpage du TP est chronologique (Binôme 1 le matin, Binôme 2 l'après-midi) plutôt que réellement simultané.

### Étape 1 — Déployer l'app sur Azure App Service en Terraform (1h30, Binôme 1)

Vous avez déjà fait ça au TP Terraform — à vous de le refaire, sans le code tout prêt cette fois. Dans `terraform/main.tf` :

```hcl
# data "azurerm_resource_group" "rg" {
#   name = ???   # rg-monitoring-${var.groupe}
# }

# resource "azurerm_service_plan" "plan" {
#   name                = ???
#   resource_group_name = ???
#   location            = ???
#   os_type             = "Linux"
#   sku_name            = "B1"
# }

# resource "azurerm_linux_web_app" "app" {
#   name                = ???
#   resource_group_name = ???
#   location            = ???
#   service_plan_id     = ???
#
#   site_config {
#     application_stack {
#       python_version = "3.11"   # même runtime que le TP Terraform
#     }
#   }
#
#   app_settings = {
#     "SCM_DO_BUILD_DURING_DEPLOYMENT" = "true"
#   }
# }
```

> 💡 Même structure que le module `app-service` du TP Terraform (`azurerm_service_plan` + `azurerm_linux_web_app`). Si vous êtes bloqués, reprenez directement ce module plutôt que de repartir de zéro.

Documentation : https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/linux_web_app

> Pas de Docker : App Service construit l'app Python directement depuis vos sources (buildpack Oryx), comme dans le TP Terraform. `terraform apply`, puis déployez le code :

```bash
cd app
az webapp up --name app-monitoring-groupe1 --resource-group rg-monitoring-groupe1 --runtime "PYTHON:3.11"
```

> ⚠️ **Ne configurez jamais de startup command manuel** (`gunicorn --bind=0.0.0.0:8000 app:app` ou équivalent) même si l'app répond 404/503 juste après le déploiement — ça casse la détection automatique de Flask par Azure et provoque une erreur `ModuleNotFoundError: No module named 'app'`. Si ça ne répond pas, attendez plutôt la fin du build (`az webapp log tail --name <app> --resource-group <rg>`).

Vérifiez : `curl https://app-monitoring-groupe1.azurewebsites.net/health`

### Étape 2 — Double instrumentation de l'app (1h, Binôme 1)

Dans `app.py`, les deux instrumentations coexistent sans se gêner — l'une envoie vers Application Insights, l'autre expose `/metrics` pour Prometheus :

```python
from azure.monitor.opentelemetry import configure_azure_monitor
from prometheus_flask_exporter import PrometheusMetrics
import os

configure_azure_monitor(
    connection_string=os.environ["APPLICATIONINSIGHTS_CONNECTION_STRING"]
)

metrics = PrometheusMetrics(app)

erreurs_gauge = metrics.gauge(
    'log_erreurs_total', "Nombre d'erreurs détectées dans server.log"
)

@erreurs_gauge.set_function
def compter_erreurs():
    result = parse_logs(config["api"]["log_file"])
    return result["error_count"] + result["critical_count"]
```

```bash
pip install azure-monitor-opentelemetry prometheus-flask-exporter
```

Ajoutez `APPLICATIONINSIGHTS_CONNECTION_STRING` dans les `app_settings` du Terraform (valeur récupérée à l'étape 3), redéployez, puis vérifiez :

```bash
curl https://app-monitoring-groupe1.azurewebsites.net/metrics
```

### Étape 3 — Application Insights (45 min, Binôme 1)

Ajoutez au même `main.tf` :

```hcl
resource "azurerm_log_analytics_workspace" "law" {
  name                = "law-monitoring-${var.groupe}"
  resource_group_name = data.azurerm_resource_group.rg.name
  location            = data.azurerm_resource_group.rg.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

resource "azurerm_application_insights" "appi" {
  name                = "appi-monitoring-${var.groupe}"
  resource_group_name = data.azurerm_resource_group.rg.name
  location            = data.azurerm_resource_group.rg.location
  workspace_id        = azurerm_log_analytics_workspace.law.id
  application_type    = "web"
}
```

**Pourquoi un Log Analytics Workspace d'abord** : Application Insights ne fonctionne plus en mode "classique" isolé depuis 2018 — il doit être rattaché à un workspace, qui est le véritable entrepôt de données interrogé en KQL.

`terraform apply`, récupérez la connection string (`terraform output -raw app_insights_connection_string`), injectez-la dans les `app_settings` de l'App Service, redéployez.

---

### Étape 4 — Azure Monitor Workspace + VM Prometheus (2h30, Binôme 2)

**Pourquoi une VM et pas un simple conteneur** : l'authentification par identité managée pour le `remote_write` Prometheus est officiellement documentée et validée par Microsoft pour les VM/VMSS et AKS — pas (encore) pour Container Apps. On utilise donc une petite VM Linux, ce qui reste dans vos compétences (Linux, cloud-init) vues plus tôt dans la formation.

**4.1 — Le workspace Prometheus managé**

```hcl
resource "azurerm_monitor_workspace" "amw" {
  name                = "amw-monitoring-${var.groupe}"
  resource_group_name = data.azurerm_resource_group.rg.name
  location            = data.azurerm_resource_group.rg.location
}
```

Créer ce workspace **crée automatiquement**, en arrière-plan, un Data Collection Endpoint et un Data Collection Rule dédiés — vous n'avez pas à les créer vous-même.

**4.2 — La VM qui héberge Prometheus**

```hcl
resource "azurerm_linux_virtual_machine" "prometheus_vm" {
  name                = "vm-prometheus-${var.groupe}"
  resource_group_name = data.azurerm_resource_group.rg.name
  location            = data.azurerm_resource_group.rg.location
  size                = "Standard_D2s_v3" # pas Standard_B1s : indisponible sur cet abonnement de formation
  admin_username      = "azureuser"

  identity {
    type = "SystemAssigned"
  }

  admin_ssh_key {
    username   = "azureuser"
    public_key = file("~/.ssh/id_rsa.pub")
  }

  network_interface_ids = [azurerm_network_interface.nic.id]

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts"
    version   = "latest"
  }

  custom_data = base64encode(<<-EOF
    #!/bin/bash
    # Version 3.12.0, PAS 2.53.0 : l'identité managée SYSTÈME (notre cas, client_id vide
    # dans prometheus.yml à l'étape 5) nécessite Prometheus 3.50+ selon la doc Microsoft.
    # Avec une version plus ancienne, Prometheus plante au démarrage avec l'erreur "must
    # provide an Azure Managed Identity client_id in the Azure AD config".
    apt-get update
    apt-get install -y wget
    useradd --no-create-home --shell /bin/false prometheus
    wget https://github.com/prometheus/prometheus/releases/download/v3.12.0/prometheus-3.12.0.linux-amd64.tar.gz
    tar xvf prometheus-3.12.0.linux-amd64.tar.gz
    cp prometheus-3.12.0.linux-amd64/prometheus /usr/local/bin/
    mkdir -p /etc/prometheus
  EOF
  )
}
```

> Il vous faut aussi un réseau (VNet, subnet, IP publique ou Bastion, NSG) — reprenez le module réseau que vous avez déjà écrit dans le TP Terraform, en autorisant le port 9090 (interface Prometheus) depuis votre IP uniquement.

**4.3 — Le rôle qui permet à la VM d'écrire dans le workspace**

```hcl
resource "azurerm_role_assignment" "prometheus_publisher" {
  scope                = azurerm_monitor_workspace.amw.default_data_collection_rule_id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = azurerm_linux_virtual_machine.prometheus_vm.identity[0].principal_id
}
```

> **Délai à anticiper** : l'attribution de rôle met jusqu'à 30 minutes à se propager. Si vous voyez une erreur `403` dans les logs Prometheus juste après l'apply, ce n'est pas forcément une erreur de config — patientez avant de tout re-vérifier.

> **Attention, ce rôle ne suffit pas pour l'étape 5** : `Monitoring Metrics Publisher` autorise la VM à *écrire* des métriques (remote_write), mais pas à *lire* les ressources Data Collection Endpoint/Rule elles-mêmes. Sans le rôle ci-dessous, les commandes `az monitor data-collection ... show` de l'étape suivante échoueront en `AuthorizationFailed` même avec le rôle précédent bien en place.

```hcl
resource "azurerm_role_assignment" "prometheus_dce_reader" {
  scope                = azurerm_monitor_workspace.amw.default_data_collection_endpoint_id
  role_definition_name = "Monitoring Reader"
  principal_id         = azurerm_linux_virtual_machine.prometheus_vm.identity[0].principal_id
}

resource "azurerm_role_assignment" "prometheus_dcr_reader" {
  scope                = azurerm_monitor_workspace.amw.default_data_collection_rule_id
  role_definition_name = "Monitoring Reader"
  principal_id         = azurerm_linux_virtual_machine.prometheus_vm.identity[0].principal_id
}
```

`terraform apply`, puis connectez-vous en SSH à la VM pour finir la configuration.

### Étape 5 — Configurer le remote_write (1h, Binôme 2)

Récupérez les deux informations nécessaires (leurs noms exacts de champ peuvent varier légèrement selon la version de la CLI — inspectez la sortie JSON si besoin) :

```bash
# Endpoint d'ingestion metrics du Data Collection Endpoint auto-créé
# Attention à l'espace : "data-collection endpoint" (deux mots), pas
# "data-collection-endpoint" (un seul mot à tiret) — cette dernière forme
# n'est pas reconnue par az cli et renvoie "not recognized by the system".
DCE_ID=$(terraform output -raw dce_id)
az monitor data-collection endpoint show --ids "$DCE_ID" --query metricsIngestionEndpoint -o tsv

# Immutable ID du Data Collection Rule auto-créé (même remarque : "data-collection rule")
DCR_ID=$(terraform output -raw dcr_id)
az monitor data-collection rule show --ids "$DCR_ID" --query immutableId -o tsv

# Client ID de l'identité managée de la VM
az vm identity show --name vm-prometheus-groupe1 --resource-group rg-monitoring-groupe1 --query principalId -o tsv
```

Sur la VM, créez `/etc/prometheus/prometheus.yml` :

```yaml
global:
  scrape_interval: 30s

scrape_configs:
  - job_name: 'log-analyser-app'
    scheme: https
    static_configs:
      - targets: ['app-monitoring-groupe1.azurewebsites.net']

remote_write:
  - url: "<DCE-endpoint>/dataCollectionRules/<DCR-immutable-id>/streams/Microsoft-PrometheusMetrics/api/v1/write?api-version=2023-04-24"
    azuread:
      cloud: 'AzurePublic'
      managed_identity:
        client_id: ""   # vide = identité système, comme demandé pour system-assigned
```

Lancez Prometheus :

```bash
sudo /usr/local/bin/prometheus --config.file=/etc/prometheus/prometheus.yml &
```

**Validation** : dans le portail Azure, ouvrez votre Azure Monitor Workspace → **Prometheus Explorer**, tapez `log_erreurs_total` — vous devez voir vos données apparaître (laissez quelques minutes).

---

## Jour 2 — Dashboard unifié, alertes, restitution

### Étape 6 — Azure Managed Grafana, dashboard unifié (2h, toute l'équipe)

```hcl
resource "azurerm_dashboard_grafana" "grafana" {
  name                   = "grafana-monitoring-${var.groupe}"
  resource_group_name    = data.azurerm_resource_group.rg.name
  location               = data.azurerm_resource_group.rg.location
  grafana_major_version  = "12" # obligatoire (pas de valeur par défaut) ; si "12" est refusé au
                                 # moment de votre TP, le message d'erreur de terraform apply vous
                                 # donnera la liste des versions valides — ça change souvent

  identity {
    type = "SystemAssigned"
  }
}

resource "azurerm_role_assignment" "grafana_monitoring_reader" {
  scope                = data.azurerm_resource_group.rg.id
  role_definition_name = "Monitoring Reader"
  principal_id         = azurerm_dashboard_grafana.grafana.identity[0].principal_id
}
```

Dans Grafana (`terraform output grafana_endpoint`), ajoutez **deux sources de données Azure Monitor** — une seule ressource "Azure Monitor" gère en réalité les deux modes (Logs et Prometheus), sélectionnez le bon mode par panneau. Construisez un dashboard avec au moins 4 panneaux :

| Panneau | Source | Requête |
|---|---|---|
| Requêtes par minute | Azure Monitor Logs (KQL) | `requests \| summarize count() by bin(timestamp, 1m)` |
| Taux d'échec (%) | Azure Monitor Logs (KQL) | `requests \| summarize total=count(), failed=countif(success==false) by bin(timestamp,5m) \| extend taux=100.0*failed/total` |
| Nombre d'erreurs logs (métrique métier) | Azure Monitor Workspace (PromQL) | `log_erreurs_total` |
| Disponibilité de l'app (métrique technique) | Azure Monitor Workspace (PromQL) | `up{job="log-analyser-app"}` |

### Étape 7 — Deux alertes complémentaires (1h30)

**Alerte 1 — sur la métrique Prometheus (PromQL)** :

```hcl
resource "azurerm_monitor_action_group" "ag" {
  name                = "ag-monitoring-${var.groupe}"
  resource_group_name = data.azurerm_resource_group.rg.name
  short_name          = "alertmonit"

  email_receiver {
    name          = "formateur"
    email_address = "formateur@simplon.co"
  }
}

resource "azurerm_monitor_alert_prometheus_rule_group" "alerte_erreurs" {
  name                = "alerte-erreurs-${var.groupe}"
  resource_group_name = data.azurerm_resource_group.rg.name
  location            = data.azurerm_resource_group.rg.location
  cluster_name        = azurerm_monitor_workspace.amw.name
  scopes              = [azurerm_monitor_workspace.amw.id]

  rule {
    enabled    = true
    expression = "log_erreurs_total > 5"
    severity   = 2

    action {
      action_group_id = azurerm_monitor_action_group.ag.id
    }
  }
}
```

**Alerte 2 — sur Application Insights (scheduled query, déjà vu)** :

```hcl
resource "azurerm_monitor_scheduled_query_rules_alert_v2" "alerte_taux_erreur" {
  name                 = "alerte-taux-erreur-${var.groupe}"
  resource_group_name  = data.azurerm_resource_group.rg.name
  location             = data.azurerm_resource_group.rg.location
  evaluation_frequency = "PT5M"
  window_duration      = "PT5M"
  scopes               = [azurerm_application_insights.appi.id]
  severity             = 2

  criteria {
    query                   = "requests | where success == false"
    time_aggregation_method = "Count"
    threshold               = 5
    operator                = "GreaterThan"
  }

  action {
    action_groups = [azurerm_monitor_action_group.ag.id]
  }
}
```

**Pourquoi deux alertes plutôt qu'une** : c'est le cœur du "monitoring étendu" — un incident métier (beaucoup d'erreurs dans les logs) et un incident technique (l'API répond mal) ne se détectent pas de la même façon ni au même endroit. En restitution, vous comparerez les deux délais de déclenchement.

### Étape 8 — Simuler un incident (45 min)

```bash
for i in {1..30}; do curl -s https://app-monitoring-groupe1.azurewebsites.net/api/route-inexistante; done
```

**Livrable :** capture des deux alertes passées à l'état déclenché.

### Étape 9 — Restitution (1h, toute la promo)

Chaque équipe présente en 10 minutes : son dashboard unifié, la démonstration des deux alertes, et une réponse à cette question : *"qu'est-ce qui vous a pris le plus de temps entre Application Insights et Prometheus managé — et pourquoi, à votre avis, cette différence disparaîtra en grande partie une fois vos apps sur AKS ?"*

> Indice pour vous préparer : sur AKS, Prometheus managé s'active avec une seule option sur le cluster (`az aks enable-addons`) — pas de VM, pas de remote_write manuel à configurer. Vous venez de faire à la main ce qu'un addon fera pour vous dans quelques semaines.

---

## Critères d'évaluation

| Critère | Points |
|---|---|
| App déployée sur App Service via Terraform, sans Docker | 2 pts |
| Double instrumentation fonctionnelle (App Insights + `/metrics`) | 3 pts |
| Azure Monitor Workspace + remote_write fonctionnel (donnée visible dans Prometheus Explorer) | 4 pts |
| Dashboard Grafana unifié, 4 panneaux minimum, 2 sources de données | 4 pts |
| Les deux alertes configurées et déclenchement démontré | 5 pts |
| Restitution claire, réponse argumentée sur le lien avec AKS | 2 pts |
| Nettoyage (`terraform destroy`) | 1 pt |
| **Total** | **21 pts**, ramené sur 20 (en cas de blocage justifié et documenté sur le `remote_write`, voir le repli mentionné en introduction) |

---

## Nettoyage en fin de TP

```bash
terraform destroy -var="groupe=groupe1"
```

> Ne supprimez pas le resource group lui-même — créé par le formateur, réutilisé pour la suite. Azure Managed Grafana, Application Insights et la VM sont facturés à l'usage : ne laissez rien tourner après le TP.
