#!/bin/bash
# setup_lb.sh - 優先度制御（Preferred Backends）構成のGlobal External ALBを構築するスクリプト

set -euo pipefail

PROJECT_ID="your-project-id"
LB_NAME="multi-region-lb"
IP_NAME="lb-anycast-ip"
HEALTH_CHECK_NAME="lb-health-check"
URL_MAP_NAME="lb-url-map"
HTTP_PROXY_NAME="lb-http-proxy"
FORWARDING_RULE_NAME="lb-forwarding-rule"

BACKEND_GLOBAL="backend-service-global"

NEG_NAME_A="tokyo-neg"
NEG_NAME_B="london-neg"

echo "=== [1/7] 外部グローバルIPアドレスを作成します ==="
if gcloud compute addresses describe "${IP_NAME}" --global --format="value(name)" &>/dev/null; then
    echo "IPアドレス '${IP_NAME}' は既に存在します。"
else
    gcloud compute addresses create "${IP_NAME}" --global --ip-version=IPV4
fi
IP_ADDRESS=$(gcloud compute addresses describe "${IP_NAME}" --global --format="value(address)")
echo "取得したIPアドレス: ${IP_ADDRESS}"

echo "=== [2/7] ヘルスチェックを作成します ==="
if gcloud compute health-checks describe "${HEALTH_CHECK_NAME}" --global --format="value(name)" &>/dev/null; then
    echo "ヘルスチェック '${HEALTH_CHECK_NAME}' は既に存在します。ポートとパスを更新します。"
    gcloud compute health-checks update http "${HEALTH_CHECK_NAME}" \
        --global \
        --port=80 \
        --request-path="/healthz" \
        --project="${PROJECT_ID}"
else
    gcloud compute health-checks create http "${HEALTH_CHECK_NAME}" \
        --global \
        --port=80 \
        --request-path="/healthz"
fi

echo "=== [3/7] 統合グローバル Backend Service を作成します ==="
if gcloud compute backend-services describe "${BACKEND_GLOBAL}" --global --format="value(name)" &>/dev/null; then
    echo "Backend Service '${BACKEND_GLOBAL}' は既に存在します。アフィニティ設定を更新します。"
    gcloud compute backend-services update "${BACKEND_GLOBAL}" \
        --global \
        --protocol=HTTP \
        --health-checks="${HEALTH_CHECK_NAME}" \
        --session-affinity=STRONG_COOKIE_AFFINITY \
        --affinity-cookie-name="GCLB_STATEFUL" \
        --affinity-cookie-ttl=1800 \
        --connection-draining-timeout=5 \
        --project="${PROJECT_ID}"
else
    gcloud compute backend-services create "${BACKEND_GLOBAL}" \
        --global \
        --protocol=HTTP \
        --health-checks="${HEALTH_CHECK_NAME}" \
        --load-balancing-scheme=EXTERNAL_MANAGED \
        --session-affinity=STRONG_COOKIE_AFFINITY \
        --affinity-cookie-name="GCLB_STATEFUL" \
        --affinity-cookie-ttl=1800 \
        --connection-draining-timeout=5
fi

echo "=== [4/7] GKEのNEG情報を取得し、全バックエンドを優先度 PREFERRED で登録します ==="
echo "NEGの生成を確認中..."
ZONES_A=""
ZONES_B=""
for i in {1..30}; do
    ZONES_A=$(gcloud compute network-endpoint-groups list --filter="name=${NEG_NAME_A}" --format="value(zone)" --project="${PROJECT_ID}" || echo "")
    ZONES_B=$(gcloud compute network-endpoint-groups list --filter="name=${NEG_NAME_B}" --format="value(zone)" --project="${PROJECT_ID}" || echo "")
    
    if [ -n "$(echo "${ZONES_A}" | tr -d '[:space:]')" ] && [ -n "$(echo "${ZONES_B}" | tr -d '[:space:]')" ]; then
        echo "NEGが見つかりました。"
        break
    fi
    echo "NEGがまだ作成されていません。30秒後に再確認します... ($i/30)"
    sleep 30
done

if [ -z "${ZONES_A}" ] || [ -z "${ZONES_B}" ]; then
    echo "エラー: NEGがタイムアウト時間内に作成されませんでした。"
    exit 1
fi

# 東京のNEGを PREFERRED で追加/更新
for zone in ${ZONES_A}; do
    zone=$(echo "${zone}" | tr -d '[:space:]')
    [ -z "${zone}" ] && continue
    echo "東京 NEG (${zone}) の追加/優先度 PREFERRED 設定を試みます..."
    ADD_OUT=$(gcloud compute backend-services add-backend "${BACKEND_GLOBAL}" \
        --global \
        --network-endpoint-group="${NEG_NAME_A}" \
        --network-endpoint-group-zone="${zone}" \
        --balancing-mode=RATE \
        --max-rate-per-endpoint=100 \
        --capacity-scaler=1.0 \
        --preference=PREFERRED \
        --project="${PROJECT_ID}" 2>&1) || {
            if echo "${ADD_OUT}" | grep -q -i "Duplicate"; then
                echo "東京 NEG (${zone}) は既に登録済みです。優先度を PREFERRED に更新します。"
                gcloud compute backend-services update-backend "${BACKEND_GLOBAL}" \
                    --global \
                    --network-endpoint-group="${NEG_NAME_A}" \
                    --network-endpoint-group-zone="${zone}" \
                    --preference=PREFERRED \
                    --project="${PROJECT_ID}"
            else
                echo "エラーが発生しました: ${ADD_OUT}" >&2
                exit 1
            fi
        }
done

# ロンドンのNEGを PREFERRED で追加/更新
for zone in ${ZONES_B}; do
    zone=$(echo "${zone}" | tr -d '[:space:]')
    [ -z "${zone}" ] && continue
    echo "ロンドン NEG (${zone}) の追加/優先度 PREFERRED 設定を試みます..."
    ADD_OUT=$(gcloud compute backend-services add-backend "${BACKEND_GLOBAL}" \
        --global \
        --network-endpoint-group="${NEG_NAME_B}" \
        --network-endpoint-group-zone="${zone}" \
        --balancing-mode=RATE \
        --max-rate-per-endpoint=100 \
        --capacity-scaler=1.0 \
        --preference=PREFERRED \
        --project="${PROJECT_ID}" 2>&1) || {
            if echo "${ADD_OUT}" | grep -q -i "Duplicate"; then
                echo "ロンドン NEG (${zone}) は既に登録済みです。優先度を PREFERRED に更新します。"
                gcloud compute backend-services update-backend "${BACKEND_GLOBAL}" \
                    --global \
                    --network-endpoint-group="${NEG_NAME_B}" \
                    --network-endpoint-group-zone="${zone}" \
                    --preference=PREFERRED \
                    --project="${PROJECT_ID}"
            else
                echo "エラーが発生しました: ${ADD_OUT}" >&2
                exit 1
            fi
        }
done

echo "=== [5/7] URL Map を作成します (初期状態: デフォルトはグローバルサービスのみ) ==="
if gcloud compute url-maps describe "${URL_MAP_NAME}" --global --format="value(name)" &>/dev/null; then
    echo "URL Map '${URL_MAP_NAME}' は既に存在します。デフォルトサービスをグローバルにリセットします。"
    gcloud compute url-maps set-default-service "${URL_MAP_NAME}" \
        --default-service="${BACKEND_GLOBAL}" \
        --global \
        --project="${PROJECT_ID}"
else
    gcloud compute url-maps create "${URL_MAP_NAME}" \
        --global \
        --default-service="${BACKEND_GLOBAL}"
fi

echo "=== [6/7] Target HTTP Proxy を作成します ==="
if gcloud compute target-http-proxies describe "${HTTP_PROXY_NAME}" --global --format="value(name)" &>/dev/null; then
    echo "HTTP Proxy '${HTTP_PROXY_NAME}' は既に存在します。"
else
    gcloud compute target-http-proxies create "${HTTP_PROXY_NAME}" \
        --global \
        --url-map="${URL_MAP_NAME}"
fi

echo "=== [7/7] Global Forwarding Rule を作成します ==="
if gcloud compute forwarding-rules describe "${FORWARDING_RULE_NAME}" --global --format="value(name)" &>/dev/null; then
    echo "Forwarding Rule '${FORWARDING_RULE_NAME}' は既に存在します。"
else
    gcloud compute forwarding-rules create "${FORWARDING_RULE_NAME}" \
        --global \
        --target-http-proxy="${HTTP_PROXY_NAME}" \
        --ports=80 \
        --address="${IP_NAME}" \
        --load-balancing-scheme=EXTERNAL_MANAGED
fi

echo ""
echo "ロードバランサー（優先度制御 PREFERRED 構成）の構築が完了しました！"
echo "--------------------------------------------------"
echo "検証用IPアドレス: http://${IP_ADDRESS}/"
echo "--------------------------------------------------"
echo "※ヘルスチェックがGreenになるまで5〜10分程度お待ちください。"
echo "疎通確認後、scripts/verify.py を実行して検証を開始してください。"
