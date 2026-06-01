#!/bin/bash
# deploy_app.sh - GKEクラスターにデモアプリケーションとStandalone NEG Serviceをデプロイするスクリプト

set -euo pipefail

PROJECT_ID="your-project-id"
REGION_A="asia-northeast1"   # 東京
REGION_B="europe-west2"      # ロンドン

CLUSTER_A="cluster-tokyo"
CLUSTER_B="cluster-london"

NEG_NAME_A="tokyo-neg"
NEG_NAME_B="london-neg"

deploy_to_cluster() {
    local cluster_name=$1
    local region=$2
    local label=$3  # tokyo or london
    local neg_name=$4

    echo "--- クラスター '${cluster_name}' (${region}) に接続します ---"
    gcloud container clusters get-credentials "${cluster_name}" --region="${region}" --project="${PROJECT_ID}"

    echo "マニフェストを適用します..."
    cat <<EOF | kubectl apply -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: hello-app-${label}
spec:
  replicas: 3
  selector:
    matchLabels:
      app: hello-app
  template:
    metadata:
      labels:
        app: hello-app
        region: ${label}
    spec:
      containers:
      - name: hello-app
        image: nginx:alpine  # 確実にシェルとsleepが存在するイメージに変更
        ports:
        - containerPort: 80  # nginxの標準ポート
        command: ["/bin/sh", "-c"]
        args:
        - |

          # verify.py が解釈できる形式でダミーのレスポンスファイルを動的に生成します
          echo "Hello, world! Version: 1.0.0 Hostname: hello-app-${label}-nginx-\$(hostname)" > /usr/share/nginx/html/index.html
          # Readiness Probe用の正常応答ファイルを生成
          echo "ok" > /usr/share/nginx/html/healthz
          nginx -g "daemon off;"
        readinessProbe:  # Readiness Probeを追加（手動ドレイン検証用）
          httpGet:
            path: /healthz
            port: 80
          periodSeconds: 3     # 3秒ごとにチェック（高速化）
          failureThreshold: 1  # 1回失敗で即座に除外
        resources:
          limits:
            cpu: 200m
            memory: 256Mi
          requests:
            cpu: 100m
            memory: 128Mi
---
apiVersion: v1
kind: Service
metadata:
  name: hello-service
  annotations:
    # Standalone NEG を作成し、名前を固定します
    cloud.google.com/neg: '{"exposed_ports": {"80":{"name": "${neg_name}"}}}'
spec:
  type: ClusterIP
  selector:
    app: hello-app
  ports:
  - port: 80
    targetPort: 80  # nginxのポート80に転送
    protocol: TCP
EOF

    echo "Podの起動を待機します..."
    kubectl rollout status deployment/hello-app-${label} --timeout=120s
}

echo "=== [1/2] 東京クラスターにアプリをデプロイします ==="
deploy_to_cluster "${CLUSTER_A}" "${REGION_A}" "tokyo" "${NEG_NAME_A}"

echo "=== [2/2] ロンドンクラスターにアプリをデプロイします ==="
deploy_to_cluster "${CLUSTER_B}" "${REGION_B}" "london" "${NEG_NAME_B}"

echo ""
echo "アプリケーションのデプロイが完了しました。"
echo "NEGがGoogle Cloud上に作成されるまで最大数分かかります。"
echo "以下のコマンドでNEGの存在を確認できます。"
echo "  gcloud compute network-endpoint-groups list --project=${PROJECT_ID}"
echo ""
echo "次に setup_lb.sh を実行してください。"
