import time
import logging
import os
from flask import Flask, jsonify
from prometheus_flask_exporter import PrometheusMetrics
from prometheus_client import Counter

# Application Insights
from azure.monitor.opentelemetry import configure_azure_monitor
from opentelemetry.instrumentation.flask import FlaskInstrumentor

app = Flask(__name__)
logging.basicConfig(level=logging.INFO)

# --- Instrumentation Application Insights ---
connection_string = os.getenv("APPLICATIONINSIGHTS_CONNECTION_STRING")
if connection_string:
    configure_azure_monitor(connection_string=connection_string)
    FlaskInstrumentor().instrument_app(app)
else:
    app.logger.warning(
        "APPLICATIONINSIGHTS_CONNECTION_STRING absente — télémétrie désactivée"
    )

# --- Instrumentation Prometheus (endpoint /metrics automatique) ---
metrics = PrometheusMetrics(app)

# --- Métrique custom : compteur d'erreurs ---
log_erreurs_total = Counter(
    "log_erreurs_total",
    "Nombre de logs ERROR ou plus critiques émis par l'application"
)


class CompteurErreursHandler(logging.Handler):
    def emit(self, record):
        if record.levelno >= logging.ERROR:
            log_erreurs_total.inc()


app.logger.addHandler(CompteurErreursHandler())


# --- Routes ---
@app.route("/")
def index():
    app.logger.info("Page d'accueil consultée")
    return jsonify({
        "message": "Hello from App Service 🚀",
        "owner": os.getenv("OWNER", "unknown")
    })


@app.route("/health")
def health():
    return jsonify({"status": "ok"}), 200


@app.route("/error")
def error():
    app.logger.error("Erreur 500 déclenchée intentionnellement")
    return jsonify({"error": "Something went wrong"}), 500


@app.route("/slow")
def slow():
    app.logger.warning("Requête lente déclenchée (3s)")
    time.sleep(3)
    return jsonify({"message": "Réponse lente", "delay_seconds": 3}), 200


@app.route("/crash")
def crash():
    app.logger.critical("CRASH simulé")
    raise RuntimeError("Simulation de crash applicatif")


# --- Gestionnaire 404 (pour que les erreurs 404 incrémentent le compteur) ---
@app.errorhandler(404)
def not_found(error):
    app.logger.error("Erreur 404 détectée : %s", error)
    return jsonify({"error": "Not found"}), 404


if __name__ == "__main__":
    port = int(os.getenv("PORT", 8000))
    app.run(host="0.0.0.0", port=port)