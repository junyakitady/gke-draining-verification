#!/bin/bash
# cleanup.sh - 検証用に作成したすべての Google Cloud リソースを削除するスクリプト

# エラーが発生しても中断せず、可能な限りすべてのリソースの削除を試みます
set +e

PROJECT_ID="your-project-id"
LB_NAME="multi-region-lb"
IP_NAME="lb-anycast-ip"
HEALTH_CHECK_NAME="lb-health-check"
URL_MAP_NAME="lb-url-map"
HTTP_PROXY_NAME="lb-http-proxy"
FORWARDING_RULE_NAME="lb-forwarding-rule"

# 3つの Backend Service
BACKEND_GLOBAL="backend-service-global"
BACKEND_TOKYO="backend-service-tokyo"
BACKEND_LONDON="backend-service-london"
OLD_BACKEND="multi-region-backend-service" # 以前の古いバックエンドサービスも残っていれば削除対象にします

CLUSTER_A="cluster-tokyo"
CLUSTER_B="cluster-london"
REGION_A="asia-northeast1"
REGION_B="europe-west2"

VPC_NAME="vpc-tok"
SUBNET_A="subnet-tokyo"
SUBNET_B="subnet-london"

ROUTER_A="router-tokyo"
ROUTER_B="router-london"
NAT_A="nat-tokyo"
NAT_B="nat-london"

echo "=== [1/7] ロードバランサーのリソースを削除します ==="

echo "Forwarding Rule を削除中..."
gcloud compute forwarding-rules delete "${FORWARDING_RULE_NAME}" --global --quiet --project="${PROJECT_ID}"

echo "Target HTTP Proxy を削除中..."
gcloud compute target-http-proxies delete "${HTTP_PROXY_NAME}" --global --quiet --project="${PROJECT_ID}"

echo "URL Map を削除中..."
gcloud compute url-maps delete "${URL_MAP_NAME}" --global --quiet --project="${PROJECT_ID}"

echo "グローバル用 Backend Service を削除中..."
gcloud compute backend-services delete "${BACKEND_GLOBAL}" --global --quiet --project="${PROJECT_ID}"

echo "東京用 Backend Service を削除中..."
gcloud compute backend-services delete "${BACKEND_TOKYO}" --global --quiet --project="${PROJECT_ID}"

echo "ロンドン用 Backend Service を削除中..."
gcloud compute backend-services delete "${BACKEND_LONDON}" --global --quiet --project="${PROJECT_ID}"

echo "古い Backend Service (もし残っていれば) を削除中..."
gcloud compute backend-services delete "${OLD_BACKEND}" --global --quiet --project="${PROJECT_ID}"

echo "ヘルスチェック を削除中..."
gcloud compute health-checks delete "${HEALTH_CHECK_NAME}" --global --quiet --project="${PROJECT_ID}"

echo "外部IPアドレス を削除中..."
gcloud compute addresses delete "${IP_NAME}" --global --quiet --project="${PROJECT_ID}"

echo "=== [2/7] GKE Autopilot クラスターを削除します (これには10〜15分程度かかります) ==="
# 非同期で削除を開始し、後で同時に待機します
echo "東京クラスター '${CLUSTER_A}' を削除中..."
gcloud container clusters delete "${CLUSTER_A}" --region="${REGION_A}" --quiet --async --project="${PROJECT_ID}"

echo "ロンドンクラスター '${CLUSTER_B}' を削除中..."
gcloud container clusters delete "${CLUSTER_B}" --region="${REGION_B}" --quiet --async --project="${PROJECT_ID}"

echo "クラスターの削除完了を待機しています..."
while true; do
    LIST_OUTPUT=$(gcloud container clusters list --project="${PROJECT_ID}" 2>/dev/null || echo "")
    
    # 両方のクラスター名がリストから消えるまで待機
    if ! echo "${LIST_OUTPUT}" | grep -qE "(${CLUSTER_A}|${CLUSTER_B})"; then
        echo "両クラスターの削除が完了しました。"
        break
    fi
    echo "削除中... 完了を待っています (1分ごとにチェック)..."
    sleep 60
done

echo "=== [3/7] Cloud NAT と Cloud Router を削除します ==="
# 既存の共有ルーター (router-tok など) は名前が異なるため、このスクリプトでは削除されず安全です

echo "東京リージョンの Cloud NAT を削除中 (新規作成されたもののみ)..."
gcloud compute routers nats delete "${NAT_A}" --router="${ROUTER_A}" --region="${REGION_A}" --quiet --project="${PROJECT_ID}" || true

echo "東京リージョンの Cloud Router を削除中 (新規作成されたもののみ)..."
gcloud compute routers delete "${ROUTER_A}" --region="${REGION_A}" --quiet --project="${PROJECT_ID}" || true

echo "ロンドンリージョンの Cloud NAT を削除中..."
gcloud compute routers nats delete "${NAT_B}" --router="${ROUTER_B}" --region="${REGION_B}" --quiet --project="${PROJECT_ID}" || true

echo "ロンドンリージョンの Cloud Router を削除中..."
gcloud compute routers delete "${ROUTER_B}" --region="${REGION_B}" --quiet --project="${PROJECT_ID}" || true


echo "=== [4/7] サブネットを削除します ==="
echo "サブネット '${SUBNET_A}' を削除中..."
gcloud compute networks subnets delete "${SUBNET_A}" --region="${REGION_A}" --quiet --project="${PROJECT_ID}"

echo "サブネット '${SUBNET_B}' を削除中..."
gcloud compute networks subnets delete "${SUBNET_B}" --region="${REGION_B}" --quiet --project="${PROJECT_ID}"

echo "=== [5/7] VPCネットワークを削除します ==="
# GKEが作成した隠れたリソース（ファイアウォールルール等）が完全に消えるまで少し時間がかかる場合があります。
# そのため、VPC削除を最大3回リトライします。
for i in {1..35}; do
    echo "VPC '${VPC_NAME}' を削除中... (試行 $i/3)"
    gcloud compute networks delete "${VPC_NAME}" --quiet --project="${PROJECT_ID}" && break
    echo "VPCの削除に失敗しました。GKEのバックエンドリソースがクリーンアップされるのを待っています（30秒後リトライ）..."
    sleep 30
done

echo "=== [6/7] ローカルのKubernetes設定（kubeconfig）をクリーンアップします ==="
kubectl config delete-context "gke_${PROJECT_ID}_${REGION_A}_${CLUSTER_A}" 2>/dev/null || true
kubectl config delete-context "gke_${PROJECT_ID}_${REGION_B}_${CLUSTER_B}" 2>/dev/null || true

echo "=== [7/7] クリーンアップ処理が終了しました ==="
echo "既存の共有VPC環境であった場合、VPCやサブネットの削除エラーが出るのは正常動作です（削除されず維持されます）。"
echo "ご自身の環境に合わせてクリーンアップ状況を確認することをお勧めします。"
