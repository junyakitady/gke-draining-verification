#!/bin/bash
# restore_lb.sh - 東京NEGの優先度を PREFERRED に戻し、通常状態へ切り戻すスクリプト

set -euo pipefail

PROJECT_ID="your-project-id"
BACKEND_GLOBAL="backend-service-global"
NEG_NAME_A="tokyo-neg"

echo "=== [1/2] GKEの東京NEGのゾーン情報を取得します ==="
ZONES_A=$(gcloud compute network-endpoint-groups list --filter="name=${NEG_NAME_A}" --format="value(zone)" --project="${PROJECT_ID}" || echo "")

if [ -z "${ZONES_A}" ]; then
    echo "エラー: NEGが見つかりません。"
    exit 1
fi

echo "=== [2/2] 東京NEGの優先度を PREFERRED に復旧（切り戻し）します ==="
for zone in ${ZONES_A}; do
    zone=$(echo "${zone}" | tr -d '[:space:]')
    [ -z "${zone}" ] && continue
    echo "東京 NEG (${zone}) の優先度を PREFERRED に設定中..."
    gcloud compute backend-services update-backend "${BACKEND_GLOBAL}" \
        --global \
        --network-endpoint-group="${NEG_NAME_A}" \
        --network-endpoint-group-zone="${zone}" \
        --preference=PREFERRED \
        --project="${PROJECT_ID}"
done

echo ""
echo "切り戻しが正常に完了しました！"
echo "東京リージョンは通常のアクティブ（PREFERRED）状態に復旧しました。"
