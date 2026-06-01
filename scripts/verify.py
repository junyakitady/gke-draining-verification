#!/usr/bin/env python3
# verify.py - Service Load Balancing Policy (Preferred Backends) を使用したセッション維持ドレイン自動検証スクリプト

import sys
import time
import subprocess
import re
import os

# 外部ライブラリ requests のインポート
try:
    import requests
except ImportError:
    print("エラー: 外部ライブラリ 'requests' が見つかりません。")
    print("Python 仮想環境 (venv) を作成し、依存パッケージをインストールしてから実行してください。")
    sys.exit(1)

PROJECT_ID = "your-project-id"
URL_MAP_NAME = "lb-url-map"
BACKEND_GLOBAL = "backend-service-global"
NEG_NAME_A = "tokyo-neg"
NEG_NAME_B = "london-neg"

def get_lb_ip():
    """gcloudコマンドからLBのIPアドレスを自動取得します"""
    try:
        print("ロードバランサーのIPアドレスを取得中...")
        cmd = ["gcloud", "compute", "addresses", "describe", "lb-anycast-ip", "--global", "--format=value(address)", f"--project={PROJECT_ID}"]
        ip = subprocess.check_output(cmd).decode("utf-8").strip()
        return ip
    except Exception as e:
        print(f"警告: IPアドレスの自動取得に失敗しました: {e}")
        ip = input("検証対象のロードバランサーIPを手動で入力してください: ").strip()
        return ip

def get_neg_zones(neg_name):
    """指定したNEGが存在する全ゾーンを取得します"""
    try:
        cmd = ["gcloud", "compute", "network-endpoint-groups", "list",
               f"--filter=name={neg_name}", "--format=value(zone)", f"--project={PROJECT_ID}"]
        zones = subprocess.check_output(cmd).decode("utf-8").strip().split()
        return [z.strip() for z in zones if z.strip()]
    except Exception as e:
        print(f"エラー: NEGゾーンの取得に失敗しました: {e}")
        sys.exit(1)

def update_backend_preference(neg_name, zones, preference):
    """指定したNEGの優先度（PREFERRED または DEFAULT）を一括更新します"""
    print(f"\n[インフラ自動更新] {neg_name} の優先度を {preference} に変更中...")
    for zone in zones:
        try:
            cmd = [
                "gcloud", "compute", "backend-services", "update-backend", BACKEND_GLOBAL,
                f"--network-endpoint-group={neg_name}",
                f"--network-endpoint-group-zone={zone}",
                f"--preference={preference}",
                "--global", "--quiet", f"--project={PROJECT_ID}"
            ]
            subprocess.check_call(cmd)
            print(f"  - ゾーン {zone}: 設定完了")
        except Exception as e:
            print(f"エラー: ゾーン {zone} の優先度更新に失敗しました: {e}")
            sys.exit(1)

def check_routing(url, session=None):
    """リクエストを送信し、到達リージョンを返します"""
    try:
        if session:
            req = requests.Request('GET', url)
            prepared = session.prepare_request(req)
            # 送信されるCookieをデバッグ用に出力
            cookie_header = prepared.headers.get('Cookie')
            if cookie_header:
                print(f"  [DEBUG] Outgoing Cookie: {cookie_header}")
            response = session.send(prepared, timeout=5, allow_redirects=False)
        else:
            response = requests.get(url, timeout=5, allow_redirects=False)
            
        if response.status_code != 200:
            return "ERROR", None

        body = response.text
        match = re.search(r"Hostname:\s+hello-app-(\w+)-", body)
        region = match.group(1) if match else "UNKNOWN"
        
        return region, response.text
    except Exception as e:
        return "ERROR", None

def main():
    print("==================================================")
    print(" Preferred Backends 優先度制御・セッション維持検証 ")
    print("==================================================")

    tokyo_zones = get_neg_zones(NEG_NAME_A)
    print(f"特定した東京 NEG ゾーン: {tokyo_zones}")

    lb_ip = get_lb_ip()
    url = f"http://{lb_ip}/"
    print(f"ターゲットURL: {url}\n")

    # 疎通確認
    print("LBへの初期疎通確認中...")
    region, _ = check_routing(url)
    if "ERROR" in region:
        print(f"エラー: LBへの接続に失敗しました。起動直後はヘルスチェック完了まで数分かかる場合があります。")
        sys.exit(1)
    print(f"疎通確認OK。現在のデフォルト到達先: {region.upper()}\n")

    # 既存ユーザー用のSession (GCLB_STATEFULアフィニティCookieを自動維持)
    user_session = requests.Session()

    # --------------------------------------------------
    # Phase 1: 通常状態での東京セッション取得
    # --------------------------------------------------
    print("--- Phase 1: 通常状態での東京セッション取得 ---")
    tokyo_established = False
    print("東京のアクティブセッションを確立中...")
    for i in range(10):
        region, _ = check_routing(url, session=user_session)
        print(f"Request {i+1}: 到達先 = {region.upper()}")
        if region == "tokyo":
            tokyo_established = True
            print(f"==> 東京のセッション（GCLB_STATEFULアフィニティ）の確立に成功しました。")
            break
        time.sleep(1)

    if not tokyo_established:
        print("エラー: 通常状態での東京への接続確立に失敗しました。")
        sys.exit(1)

    # --------------------------------------------------
    # Phase 2: 通常時のアフィニティ固定確認
    # --------------------------------------------------
    print("\n--- Phase 2: 通常時のアフィニティ固定確認 ---")
    print("確立したセッションで5回アクセスし、東京(TOKYO)に固定されるかテストします。")
    tokyo_count = 0
    for i in range(5):
        region, _ = check_routing(url, session=user_session)
        print(f"Request {i+1} (セッション継続): 到達先 = {region.upper()}")
        if region == "tokyo":
            tokyo_count += 1
        time.sleep(0.5)
    
    if tokyo_count == 5:
        print("==> 通常時のアフィニティ固定を確認できました。")
    else:
        print("==> エラー: 通常時のアフィニティ固定に失敗しました。")
        sys.exit(1)

    # --------------------------------------------------
    # Phase 3: 東京NEGの優先度を DEFAULT に引き下げ (ドレイン実行)
    # --------------------------------------------------
    print("\n--- Phase 3: 東京NEGの優先度引き下げ (DEFAULT化) ---")
    print("東京NEGの優先度を DEFAULT に下げ、ロンドン（PREFERRED）を優先させます。")
    
    # 東京の優先度を DEFAULT に変更
    update_backend_preference(NEG_NAME_A, tokyo_zones, "DEFAULT")

    print("\nグローバルLBの優先度設定の反映を待機しています（ロンドンへの新規迂回が10回連続するまでポーリング監視：最大5分）...")
    propagated = False
    consecutive_london = 0
    
    for retry in range(300):
        region, _ = check_routing(url)  # 新規リクエスト（別セッション）
        if region == "london":
            consecutive_london += 1
            print(f"  監視ポーリング試行 {retry+1}/300: 到達先 = LONDON (連続 {consecutive_london}/10)")
        else:
            if consecutive_london > 0:
                print(f"  監視ポーリング試行 {retry+1}/300: 到達先 = TOKYO (優先度同期未完了のためカウントリセット)")
            else:
                print(f"  監視ポーリング試行 {retry+1}/300: 到達先 = TOKYO")
            consecutive_london = 0
            
        if consecutive_london >= 10:
            print("==> ロードバランサーの優先度設定が全GFEノードに完全に同期されたことを確認しました！")
            propagated = True
            break
        time.sleep(1)

    if not propagated:
        print("エラー: 5分間ポーリング監視しましたが、ロードバランサーの設定同期が確認できませんでした。")
        sys.exit(1)

    # --------------------------------------------------
    # Phase 4: 新規トラフィック（Cookieなし）のロンドン優先確認
    # --------------------------------------------------
    print("\n--- Phase 4: 新規トラフィック（Cookieなし）の挙動確認 ---")
    print("Cookieを持たない新規リクエストを10回送信します。")
    print("ロンドンが PREFERRED で空きがあるため、すべてロンドン(LONDON)へ流れることを期待します。")
    
    london_count = 0
    for i in range(10):
        region, _ = check_routing(url)
        print(f"Request {i+1} (新規): 到達先 = {region.upper()}")
        if region == "london":
            london_count += 1
        time.sleep(0.5)

    print(f"\n結果: 10回中 {london_count} 回ロンドンに到達しました。")
    if london_count == 10:
        print("==> SUCCESS: 優先度制御による新規トラフィックの退避（ロンドン迂回）に成功しました。")
    else:
        print("==> FAILURE: 優先度引き下げ後も新規トラフィックの一部が東京に流れてしまっています。")
        sys.exit(1)

    # --------------------------------------------------
    # Phase 5: 既存の東京セッション（アフィニティあり）の挙動確認（★運命のテスト）
    # --------------------------------------------------
    print("\n--- Phase 5: 既存セッション（東京Cookieあり）の挙動確認 ---")
    print("東京ドレイン状態のまま、最初に確立した東京セッションで10回アクセスします。")
    print("「優先度（ロンドン優先）」と「セッションアフィニティ（東京固定）」のどちらが優先されるか検証します。")
    
    tokyo_session_count = 0
    for i in range(10):
        region, _ = check_routing(url, session=user_session)
        print(f"Request {i+1} (東京セッション継続): 到達先 = {region.upper()}")
        if region == "tokyo":
            tokyo_session_count += 1
        time.sleep(0.5)

    print(f"\n結果: 10回中 {tokyo_session_count} 回東京に到達しました。")
    
    print("\n==================================================")
    print(" 📊  検証結果の分析  ")
    print("==================================================")
    if tokyo_session_count == 10:
        print(" 【判定: セッションアフィニティが優先されました！】")
        print(" 東京NEGが DEFAULT（非優先）に下げられても、アフィニティCookieを持つ既存セッションは")
        print(" ロンドンへ強制迂回されず、正常に東京（TOKYO）のサーバーで維持され続けました。")
        print(" ==> Preferred Backends は安全なリージョンドレイン手法として『有効』です！")
    elif tokyo_session_count == 0:
        print(" 【判定: 優先度（Preference）がアフィニティより優先されました！】")
        print(" アフィニティCookieがある場合でも、優先度の高いロンドン（PREFERRED）へ強制的にルーティングされました。")
        print(" ==> Preferred Backends 変更時は、既存ユーザーのセッション維持は『不可（即時切断）』となります。")
    else:
        print(f" 【判定: 不安定なルーティング (東京: {tokyo_session_count}回, ロンドン: {10 - tokyo_session_count}回)】")
        print(" セッション維持と優先度引き下げが競合し、ルーティングが不揃いになっています。")

    print("\n==================================================")
    print(" ⚠️ 検証が完了しました ")
    print("==================================================")
    print("ロードバランサーは東京NEGの優先度が DEFAULT に引き下げられた状態（ドレイン状態）のまま維持されています。")
    print("ブラウザ等から手動で挙動を確認することができます。")
    print("確認完了後、以下のコマンドを実行して、平時（東京優先度 PREFERRED）に切り戻してください：")
    print("  ./scripts/restore_lb.sh")
    print("==================================================")

if __name__ == "__main__":
    main()
