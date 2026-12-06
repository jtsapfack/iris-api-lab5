#!/usr/bin/env bash
# Lab 5 - execute les etapes de l'enonce partie par partie et enregistre
# chaque sortie dans preuves/ (a coller dans le compte rendu).
#
# Usage (Git Bash, depuis le dossier iris-api-lab5, apres `source ~/lab5.env`) :
#   bash scripts/executer-lab5.sh p0        # outils + region
#   bash scripts/executer-lab5.sh p1        # Docker
#   bash scripts/executer-lab5.sh p2        # ACR (cree des ressources Azure)
#   bash scripts/executer-lab5.sh p3        # minikube
#   bash scripts/executer-lab5.sh p4        # AKS (cree un cluster payant ~0,10 $/h)
#   bash scripts/executer-lab5.sh p4-load   # experience 5 (HPA sous charge)
#   bash scripts/executer-lab5.sh nettoyage # supprime TOUT le groupe de ressources
# La Partie 5 (GitHub Actions) se fait a la main : voir l'enonce, etapes 8.1 a 8.8.
set -uo pipefail
set -a; [ -f ~/lab5.env ] && source ~/lab5.env; set +a
P=preuves; mkdir -p "$P"
log() { local f="$P/$1"; shift; { echo "\$ $*"; eval "$@" 2>&1; echo; } | tee -a "$f"; }
need() { for v in "$@"; do [ -n "${!v:-}" ] || { echo "Variable $v vide : faites 'source ~/lab5.env'"; exit 1; }; done; }
JSON='-H "Content-Type: application/json"'

p0() {
  : > $P/p0.txt
  log p0.txt bash scripts/verifier-outils.sh
  log p0.txt bash scripts/trouver-region.sh
  log p0.txt 'echo "$RG | $LOCATION | $NODE_SIZE | $ACR_NAME | $AKS_NAME"'
}

p1() {
  : > $P/p1.txt
  log p1.txt 'docker run --rm python:3.13-slim python -c "import sys, platform; print(sys.version, platform.machine())"'
  log p1.txt docker build -t iris-api:v1 .
  log p1.txt docker build -f Dockerfile.naive -t iris-api:naive .
  log p1.txt docker images iris-api
  log p1.txt docker image history iris-api:v1
  docker rm -f iris >/dev/null 2>&1
  log p1.txt docker run -d -p 8000:8000 --name iris iris-api:v1
  echo "Attente du health check (40 s)..."; sleep 40
  log p1.txt docker ps --filter name=iris
  log p1.txt curl -s http://localhost:8000/
  log p1.txt "curl -s -X POST http://localhost:8000/predict $JSON -d '{\"features\": [6.3, 3.3, 6.0, 2.5]}'"
  log p1.txt "curl -s -X POST http://localhost:8000/predict $JSON -d '{\"features\": [5.1, 3.5, 1.4, 0.2]}'"
  log p1.txt "curl -s -w ' HTTP %{http_code}' -X POST http://localhost:8000/predict $JSON -d '{\"features\": [1, 2]}'"
  log p1.txt "docker inspect --format '{{json .State.Health.Status}}' iris"
  log p1.txt docker run --rm iris-api:naive whoami
  log p1.txt docker run --rm iris-api:v1 whoami
  # Analyse de vulnerabilites (version de Trivy FIXEE)
  for img in iris-api:v1 iris-api:naive; do
    log p1.txt docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
      aquasec/trivy:0.76.1 image --quiet --scanners vuln --severity HIGH,CRITICAL --format table $img "| tail -25"
  done
  # Question 1.2 : cache de couches apres modification du code
  sed -i 's/"service": "iris-api"/"service": "iris-api (cache test)"/' app/main.py
  log p1.txt "docker build --progress=plain -t iris-api:cachetest . 2>&1 | grep -E '^#[0-9]+ (\\[|CACHED)' "
  git checkout -- app/main.py 2>/dev/null || sed -i 's/"service": "iris-api (cache test)"/"service": "iris-api"/' app/main.py
  docker image rm iris-api:cachetest >/dev/null 2>&1
  docker rm -f iris >/dev/null 2>&1
}

p2() {
  need RG LOCATION ACR_NAME
  : > $P/p2.txt
  log p2.txt az group create --name $RG --location $LOCATION --tags course=dscc lab=lab5 -o table
  log p2.txt az acr check-name --name $ACR_NAME -o table
  log p2.txt az acr create --resource-group $RG --name $ACR_NAME --location $LOCATION --sku Basic --tags course=dscc lab=lab5 -o table
  ACR_LOGIN_SERVER=$(az acr show --name $ACR_NAME --query loginServer -o tsv)
  grep -q ACR_LOGIN_SERVER ~/lab5.env || echo "ACR_LOGIN_SERVER=$ACR_LOGIN_SERVER" >> ~/lab5.env
  log p2.txt az acr login --name $ACR_NAME
  log p2.txt docker tag iris-api:v1 $ACR_LOGIN_SERVER/iris-api:v1
  log p2.txt docker push $ACR_LOGIN_SERVER/iris-api:v1
  log p2.txt docker build --build-arg APP_VERSION=2.0.0 -t $ACR_LOGIN_SERVER/iris-api:v2 .
  log p2.txt docker push $ACR_LOGIN_SERVER/iris-api:v2
  log p2.txt az acr repository show-tags --name $ACR_NAME --repository iris-api -o table
  log p2.txt az acr show --name $ACR_NAME --query "'{admin:adminUserEnabled,sku:sku.name,region:location}'" -o table
}

p3() {
  : > $P/p3.txt
  log p3.txt minikube start --driver=docker --cpus=2 --memory=3g
  log p3.txt minikube addons enable metrics-server
  log p3.txt kubectl get nodes
  log p3.txt minikube image load iris-api:v1
  log p3.txt kubectl apply -f k8s/namespace.yaml -f k8s/configmap.yaml
  kubectl -n iris create secret generic iris-secret --from-literal=API_KEY=$(openssl rand -hex 16)
  log p3.txt kubectl apply -f k8s/deployment.yaml -f k8s/service.yaml
  kubectl config set-context --current --namespace=iris >/dev/null
  log p3.txt kubectl rollout status deployment/iris-api --timeout=180s
  log p3.txt kubectl get pods -o wide
  log p3.txt kubectl exec deploy/iris-api -- id
  kubectl port-forward svc/iris-api 8080:80 >/dev/null 2>&1 & PF=$!; sleep 3
  URL=http://127.0.0.1:8080
  log p3.txt curl -s $URL/
  # Experience 1a : suppression d'un pod
  POD=$(kubectl get pods -l app=iris-api -o jsonpath='{.items[0].metadata.name}')
  log p3.txt kubectl delete pod $POD --wait=false
  for i in 1 2 3 4 5; do log p3.txt kubectl get pods; sleep 3; done
  # Experience 1b : le processus meurt
  POD=$(kubectl get pods -l app=iris-api -o jsonpath='{.items[0].metadata.name}')
  log p3.txt "kubectl exec $POD -- python -c 'import os, signal; os.kill(1, signal.SIGTERM)'"
  for i in 1 2 3 4; do log p3.txt kubectl get pods; sleep 4; done
  # Experience 2 : services sans etat (port-forward vise UN pod : on passe par le Service depuis le cluster)
  local EXP2='for i in $(seq 1 12); do
      curl -s -X POST http://iris-api/predict -H "Content-Type: application/json" \
        -d "{\"features\": [5.1, 3.5, 1.4, 0.2]}" | grep -o "\"pod\":\"[^\"]*\""; echo; done | sort | uniq -c
    for i in 1 2 3 4; do curl -s http://iris-api/stats; echo; done'
  { echo '$ (12 x POST /predict puis 4 x GET /stats via le Service, depuis un pod curl)';
    kubectl run curl-exp2 --rm -i --restart=Never --image=curlimages/curl:8.11.1 -- sh -c "$EXP2" 2>&1; echo; } | tee -a $P/p3.txt
  # Experience 3 : ConfigMap et Secret
  KEY=$(kubectl get secret iris-secret -o jsonpath='{.data.API_KEY}' | base64 --decode)
  log p3.txt "curl -s -H \"X-API-Key: \$KEY\" $URL/admin/config"
  sed -i 's/LOG_LEVEL: "INFO"/LOG_LEVEL: "DEBUG"/' k8s/configmap.yaml
  log p3.txt kubectl apply -f k8s/configmap.yaml
  log p3.txt "curl -s -H \"X-API-Key: \$KEY\" $URL/admin/config"
  kill $PF 2>/dev/null
  log p3.txt "kubectl rollout restart deployment/iris-api && kubectl rollout status deployment/iris-api"
  kubectl port-forward svc/iris-api 8080:80 >/dev/null 2>&1 & PF=$!; sleep 3
  log p3.txt "curl -s -H \"X-API-Key: \$KEY\" $URL/admin/config"
  kill $PF 2>/dev/null
  sed -i 's/LOG_LEVEL: "DEBUG"/LOG_LEVEL: "INFO"/' k8s/configmap.yaml
  log p3.txt kubectl apply -f k8s/hpa.yaml
  sleep 75; log p3.txt kubectl get hpa
}

p4() {
  need RG LOCATION NODE_SIZE ACR_NAME AKS_NAME ACR_LOGIN_SERVER
  : > $P/p4.txt
  log p4.txt "az vm list-usage --location $LOCATION -o table | grep -iE 'Total Regional|Basv2|BSv2|DASv5'"
  if ! az aks show -g $RG -n $AKS_NAME -o none 2>/dev/null; then
    log p4.txt az aks create --resource-group $RG --name $AKS_NAME --location $LOCATION --tier free \
      --node-count 1 --node-vm-size $NODE_SIZE --attach-acr $ACR_NAME --tags course=dscc lab=lab5 --output none
  fi
  log p4.txt az aks show --resource-group $RG --name $AKS_NAME -o table --query \
    "'{Etat:provisioningState,Alim:powerState.code,Version:currentKubernetesVersion,Tier:sku.tier,Noeuds:agentPoolProfiles[0].count,Taille:agentPoolProfiles[0].vmSize}'"
  log p4.txt az aks get-credentials --resource-group $RG --name $AKS_NAME --overwrite-existing
  log p4.txt kubectl get nodes -o wide
  log p4.txt az aks check-acr --resource-group $RG --name $AKS_NAME --acr $ACR_LOGIN_SERVER "| tail -3"
  sed -i "s#image: iris-api:v1#image: $ACR_LOGIN_SERVER/iris-api:v1#" k8s/deployment.yaml
  sed -i 's#ENVIRONMENT: "minikube"#ENVIRONMENT: "aks"#' k8s/configmap.yaml
  log p4.txt kubectl apply -f k8s/namespace.yaml
  kubectl -n iris create secret generic iris-secret --from-literal=API_KEY=$(openssl rand -hex 16)
  log p4.txt kubectl apply -f k8s/
  kubectl config set-context --current --namespace=iris >/dev/null
  log p4.txt kubectl rollout status deployment/iris-api --timeout=300s
  echo "Attente de l'IP publique..."
  for i in $(seq 1 40); do
    EXTERNAL_IP=$(kubectl get svc iris-api -o jsonpath='{.status.loadBalancer.ingress[0].ip}'); [ -n "$EXTERNAL_IP" ] && break; sleep 5; done
  grep -q EXTERNAL_IP ~/lab5.env || echo "EXTERNAL_IP=$EXTERNAL_IP" >> ~/lab5.env
  log p4.txt kubectl get svc iris-api
  log p4.txt curl -s http://$EXTERNAL_IP/
  log p4.txt "curl -s -X POST http://$EXTERNAL_IP/predict $JSON -d '{\"features\": [5.9, 3.0, 4.2, 1.5]}'"
  # Experience 4 : rolling update v1 -> v2 avec boucle de requetes en arriere-plan
  ( while true; do curl -s --max-time 2 http://$EXTERNAL_IP/ | grep -o '"version":"[^"]*"' || echo ERREUR; sleep 0.5; done ) > $P/p4_boucle.txt 2>&1 & LOOP=$!
  sleep 3
  log p4.txt kubectl set image deployment/iris-api iris-api=$ACR_LOGIN_SERVER/iris-api:v2
  kubectl annotate deployment/iris-api kubernetes.io/change-cause="v2.0.0 (set image)" --overwrite >/dev/null
  log p4.txt kubectl rollout status deployment/iris-api
  log p4.txt kubectl rollout history deployment/iris-api
  log p4.txt kubectl set image deployment/iris-api iris-api=$ACR_LOGIN_SERVER/iris-api:v9
  sleep 45; log p4.txt kubectl get pods
  log p4.txt kubectl rollout undo deployment/iris-api
  log p4.txt kubectl rollout status deployment/iris-api
  sleep 5; kill $LOOP 2>/dev/null
  { echo "== Boucle pendant le rolling update (comptage) =="; sort $P/p4_boucle.txt | uniq -c; } | tee -a $P/p4.txt
  # Auto-reparation sur AKS
  POD=$(kubectl get pods -l app=iris-api -o jsonpath='{.items[0].metadata.name}')
  log p4.txt kubectl delete pod $POD --wait=false
  sleep 15; log p4.txt kubectl get pods
}

p4_load() {
  : > $P/p4_hpa.txt
  ( kubectl get hpa iris-api --watch ) >> $P/p4_hpa.txt 2>&1 & W=$!
  kubectl delete pod load-gen --ignore-not-found >/dev/null
  BODY='{"features":[6.3,3.3,6.0,2.5]}'
  kubectl run load-gen --restart=Never --image=busybox:1.37 -- /bin/sh -c \
    "while true; do wget -q -O /dev/null --header 'Content-Type: application/json' --post-data '$BODY' http://iris-api/predict; done"
  for i in 1 2 3 4 5 6; do sleep 30; { date +%T; kubectl top pods; kubectl get pods -o wide; } >> $P/p4_top.txt 2>&1; done
  kubectl delete pod load-gen
  sleep 120; kill $W 2>/dev/null
  cat $P/p4_hpa.txt
}

nettoyage() {
  need RG AKS_NAME
  : > $P/nettoyage.txt
  kubectl config use-context $AKS_NAME >/dev/null 2>&1 && log nettoyage.txt kubectl delete namespace iris
  minikube delete
  log nettoyage.txt az group delete --name $RG --yes --no-wait
  echo "Attente de la suppression (jusqu'a 15 min)..."
  for i in $(seq 1 30); do [ "$(az group exists --name $RG)" = "false" ] && break; sleep 30; done
  log nettoyage.txt az group exists --name $RG
  log nettoyage.txt "az group list --query \"[?starts_with(name, 'MC_rg-lab5')].name\" -o tsv"
  log nettoyage.txt az resource list --tag lab=lab5 -o table
  kubectl config delete-context $AKS_NAME >/dev/null 2>&1
}

case "${1:-}" in
  p0) p0;; p1) p1;; p2) p2;; p3) p3;; p4) p4;; p4-load) p4_load;; nettoyage) nettoyage;;
  *) sed -n '2,14p' "$0";;
esac
