#!/bin/bash
# setup_infra.sh - GKEマルチリージョン検証用のインフラ（VPC, GKE Autopilot）を構築するスクリプト

set -euo pipefail

PROJECT_ID="your-project-id"
VPC_NAME="vpc-tok"
REGION_A="asia-northeast1"   # 東京
REGION_B="europe-west2"      # ロンドン

SUBNET_A="subnet-tokyo"
SUBNET_B="subnet-london"

IP_RANGE_A="10.0.1.0/24"
IP_RANGE_B="10.0.2.0/24"

CLUSTER_A="cluster-tokyo"
CLUSTER_B="cluster-london"

ROUTER_A="router-tokyo"
ROUTER_B="router-london"
NAT_A="nat-tokyo"
NAT_B="nat-london"

echo "=== [1/4] Google Cloud プロジェクトを設定します ==="
gcloud config set project "${PROJECT_ID}"

echo "=== [2/4] カスタムVPC '${VPC_NAME}' を作成します ==="
if gcloud compute networks describe "${VPC_NAME}" --format="value(name)" &>/dev/null; then
    echo "VPC '${VPC_NAME}' は既に存在します。作成をスキップします。"
else
    gcloud compute networks create "${VPC_NAME}" --subnet-mode=custom
fi

echo "=== [3/4] サブネットを作成します ==="
# 東京サブネット
if gcloud compute networks subnets describe "${SUBNET_A}" --region="${REGION_A}" --format="value(name)" &>/dev/null; then
    echo "サブネット '${SUBNET_A}' は既に存在します。"
else
    gcloud compute networks subnets create "${SUBNET_A}" \
        --network="${VPC_NAME}" \
        --region="${REGION_A}" \
        --range="${IP_RANGE_A}"
fi

# ロンドンサブネット
if gcloud compute networks subnets describe "${SUBNET_B}" --region="${REGION_B}" --format="value(name)" &>/dev/null; then
    echo "サブネット '${SUBNET_B}' は既に存在します。"
else
    gcloud compute networks subnets create "${SUBNET_B}" \
        --network="${VPC_NAME}" \
        --region="${REGION_B}" \
        --range="${IP_RANGE_B}"
fi

echo "=== [4/5] Cloud Router と Cloud NAT を確認・作成します ==="

# --- リージョン A (東京) の処理 ---
echo "--- リージョン ${REGION_A} のルーターとNATを確認します ---"
# 既存のルーターを検索 (VPCとリージョンでフィルタ)
EXISTING_ROUTER_A=$(gcloud compute routers list --filter="network~.*/${VPC_NAME}$ AND region~.*/${REGION_A}$" --format="value(name)" --project="${PROJECT_ID}" --limit=1 || echo "")

if [ -n "${EXISTING_ROUTER_A}" ]; then
    echo "既存の Cloud Router '${EXISTING_ROUTER_A}' が見つかりました。これを使用します。"
    ACTIVE_ROUTER_A="${EXISTING_ROUTER_A}"
else
    echo "Cloud Router '${ROUTER_A}' を新規作成します..."
    gcloud compute routers create "${ROUTER_A}" --network="${VPC_NAME}" --region="${REGION_A}" --project="${PROJECT_ID}"
    ACTIVE_ROUTER_A="${ROUTER_A}"
fi

# ACTIVE_ROUTER_A に NAT があるか確認
if gcloud compute routers describe "${ACTIVE_ROUTER_A}" --region="${REGION_A}" --format="json" --project="${PROJECT_ID}" | grep -q '"nats"'; then
    echo "Cloud Router '${ACTIVE_ROUTER_A}' には既に NAT が構成されています。新規作成をスキップします。"
else
    echo "Cloud NAT '${NAT_A}' を新規作成します..."
    gcloud compute routers nats create "${NAT_A}" \
        --router="${ACTIVE_ROUTER_A}" \
        --region="${REGION_A}" \
        --auto-allocate-nat-external-ips \
        --nat-all-subnet-ip-ranges \
        --project="${PROJECT_ID}"
fi

# --- リージョン B (ロンドン) の処理 ---
echo "--- リージョン ${REGION_B} のルーターとNATを確認します ---"
EXISTING_ROUTER_B=$(gcloud compute routers list --filter="network~.*/${VPC_NAME}$ AND region~.*/${REGION_B}$" --format="value(name)" --project="${PROJECT_ID}" --limit=1 || echo "")

if [ -n "${EXISTING_ROUTER_B}" ]; then
    echo "既存の Cloud Router '${EXISTING_ROUTER_B}' が見つかりました。これを使用します。"
    ACTIVE_ROUTER_B="${EXISTING_ROUTER_B}"
else
    echo "Cloud Router '${ROUTER_B}' を新規作成します..."
    gcloud compute routers create "${ROUTER_B}" --network="${VPC_NAME}" --region="${REGION_B}" --project="${PROJECT_ID}"
    ACTIVE_ROUTER_B="${ROUTER_B}"
fi

if gcloud compute routers describe "${ACTIVE_ROUTER_B}" --region="${REGION_B}" --format="json" --project="${PROJECT_ID}" | grep -q '"nats"'; then
    echo "Cloud Router '${ACTIVE_ROUTER_B}' には既に NAT が構成されています。新規作成をスキップします。"
else
    echo "Cloud NAT '${NAT_B}' を新規作成します..."
    gcloud compute routers nats create "${NAT_B}" \
        --router="${ACTIVE_ROUTER_B}" \
        --region="${REGION_B}" \
        --auto-allocate-nat-external-ips \
        --nat-all-subnet-ip-ranges \
        --project="${PROJECT_ID}"
fi


echo "=== [5/5] GKE Autopilot クラスターを作成します (これには30分程度かかります) ==="

# 東京クラスター
if gcloud container clusters describe "${CLUSTER_A}" --region="${REGION_A}" --format="value(name)" &>/dev/null; then
    echo "クラスター '${CLUSTER_A}' は既に存在します。"
else
    echo "クラスター '${CLUSTER_A}' を作成中 (外部IPなし)..."
    gcloud container clusters create-auto "${CLUSTER_A}" \
        --region="${REGION_A}" \
        --network="${VPC_NAME}" \
        --subnetwork="${SUBNET_A}" \
        --enable-private-nodes \
        --async
    echo "東京クラスターの作成をバックグラウンドで開始しました。"
fi

# ロンドンクラスター
if gcloud container clusters describe "${CLUSTER_B}" --region="${REGION_B}" --format="value(name)" &>/dev/null; then
    echo "クラスター '${CLUSTER_B}' は既に存在します。"
else
    echo "クラスター '${CLUSTER_B}' を作成中 (外部IPなし)..."
    gcloud container clusters create-auto "${CLUSTER_B}" \
        --region="${REGION_B}" \
        --network="${VPC_NAME}" \
        --subnetwork="${SUBNET_B}" \
        --enable-private-nodes \
        --async
    echo "ロンドンクラスターの作成をバックグラウンドで開始しました。"
fi

echo ""
echo "両クラスターの作成処理を非同期で開始しました。"
echo "以下のコマンドで作成状況を確認できます。"
echo "  gcloud container clusters list"
echo ""
echo "作成が完了（STATUSがRUNNING）するまで待機します..."

while true; do
    STATUS_A=$(gcloud container clusters describe "${CLUSTER_A}" --region="${REGION_A}" --format="value(status)" 2>/dev/null || echo "PENDING")
    STATUS_B=$(gcloud container clusters describe "${CLUSTER_B}" --region="${REGION_B}" --format="value(status)" 2>/dev/null || echo "PENDING")
    
    echo "Status: ${CLUSTER_A}=${STATUS_A}, ${CLUSTER_B}=${STATUS_B}"
    
    if [ "${STATUS_A}" = "RUNNING" ] && [ "${STATUS_B}" = "RUNNING" ]; then
        echo "両クラスターの作成が完了しました！"
        break
    fi
    
    if [ "${STATUS_A}" = "DEGRADED" ] || [ "${STATUS_B}" = "DEGRADED" ] || [ "${STATUS_A}" = "ERROR" ] || [ "${STATUS_B}" = "ERROR" ]; then
        echo "エラー: クラスターの作成中に問題が発生しました。"
        exit 1
    fi
    
    sleep 60
done

echo "インフラ構築が正常に完了しました。次に deploy_app.sh を実行してください。"
