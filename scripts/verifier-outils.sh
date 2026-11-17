#!/usr/bin/env bash
# Checks that the Lab 5 tools are installed and that Docker is running.
echo "== Outils du Lab 5 =="
for t in docker az kubectl minikube git gh python3; do
  if p=$(command -v $t); then echo "  [OK] $t trouve : $p"; else echo "  [!!] $t introuvable"; fi
done
docker info >/dev/null 2>&1 && echo "  [OK] le moteur Docker tourne" || echo "  [!!] Docker ne tourne pas"
az account show >/dev/null 2>&1 && echo "  [OK] connecte a Azure ($(az account show --query name -o tsv))" || echo "  [!!] pas connecte a Azure : lancez 'az login'"
