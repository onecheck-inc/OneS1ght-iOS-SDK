# OneS1ght SDK — iOS (Swift)

[English](README.md) | [한국어](README.ko.md) | **日本語**

屋内位置インテリジェンス SDK です。アプリに組み込むと UWB（DL-TDoA）屋内測位により
訪問・動線データを収集し、ゾーンの入場・退場・滞在イベントを端末上で受け取れます。

SDK について
- GitHub: https://github.com/onecheck-inc/OneS1ght-iOS-SDK
- 開発者ドキュメント: https://docs.ones1ght.com/ja/developers/sdk/overview

---

## 動作要件

| 項目 | 要件 |
|---|---|
| UWB 測位 | **iOS 27.0 以上** ・ **iPhone 12 以降**（UWB チップ搭載） |
| BLE 測位 | UWB を使えない端末（iOS 18.0 以上） ・ コンソールへの BLE デバイス登録 — [BLE 測位](#ble-測位) |
| パッケージ導入 | iOS 18.0 以上 — 非対応端末でもアプリは正常に動作し、測位は BLE で行うか（コンソールに BLE デバイスがある場合）SDK のみ無効になります |
| ビルド環境 | Xcode 27 以上 |

SDK が実際に動作するには、キーと空間設定が先に用意されている必要があります。

| 事前準備 | 取得場所 |
|---|---|
| SDK キー (`ock_sdk_…`) | OneS1ght コンソール → **モバイル SDK** |
| 建物・フロア・ロケーターの設置 | 統合管理者（導入時に実施） |
| ゾーン | OneS1ght コンソール → **スペーススタジオ** |
| BLE デバイス・電波マップ（BLE 測位） | OneS1ght コンソール → **スペーススタジオ** → **BLE** タブ |

---

## Step 1: プロジェクト設定

Xcode → **File → Add Package Dependencies…** で以下の URL を入力します。

```
https://github.com/onecheck-inc/OneS1ght-iOS-SDK
```

`Package.swift` で追加する場合:

```swift
dependencies: [
    .package(url: "https://github.com/onecheck-inc/OneS1ght-iOS-SDK", from: "0.2.2")
],
targets: [
    .target(name: "YourApp", dependencies: [
        .product(name: "OneS1ght", package: "OneS1ght-iOS-SDK")
    ])
]
```

測位エンジンとゾーン判定エンジンは自動的に一緒に取得されるため、このパッケージを
追加するだけで済みます。

### Info.plist

**5つすべて**必要です。最初の3つは無いと権限を要求した瞬間にアプリが終了します。4つ目
（`NSLocationAlwaysAndWhenInUseUsageDescription`）は iOS 27.2 以降で「常に」を要求するときに必要です（下記参照）。

```xml
<key>NSLocationWhenInUseUsageDescription</key>
<string>店舗内での位置を把握するために使用します。</string>
<key>NSNearbyInteractionUsageDescription</key>
<string>UWB による精密測位に使用します。</string>
<key>NSBluetoothAlwaysUsageDescription</key>
<string>周辺の測位機器を検出するために使用します。</string>
<key>NSLocationAlwaysAndWhenInUseUsageDescription</key>
<string>店舗内の現在のフロアを検出するために使用します。</string>
<key>NSLocationTemporaryUsageDescriptionDictionary</key>
<dict>
    <key>Positioning</key>
    <string>正確な屋内位置を算出するために使用します。</string>
</dict>
```

> ⚠️ `NSLocationTemporaryUsageDescriptionDictionary` の中のキーは **`Positioning`**
> でなければなりません。SDK が正確な位置情報への一時的な昇格を要求する際に使う名前と
> 一字一句同じである必要があり、異なると要求は**エラーもログも無く無視されます**。
>
> 「使用中のみ」の位置情報の権限（と正確な位置情報）は SDK が要求します — そのためにアプリ側で
> `CLLocationManager` を呼ぶ必要はありません。**iOS 27.2 以降では「常に」をアプリが自ら要求する必要があります**
> （次の節）。ユーザーが「おおよその位置」を選ぶか権限を拒否した場合、測位は開始されず
> `onDebugLog` に `E2003` が残ります。

### iOS 27.2 以降: 位置情報「常に」が必須

**iOS 27.2 以降では、位置情報の許可が「常に」でないとフロアを検出できません。** 測位エンジンは BLE ビーコン領域の
監視（`CLBeaconRegion`）でフロアを選びますが、iOS 27.2 からは「使用中のみ」だとシステムがその領域を「外」と通知し続けます
— フロアが見つからず（`E3007`）座標が出ません。iOS 27.1 以前は「使用中のみ」でも動作します。

| 追加するもの | 値 |
|---|---|
| Info.plist `NSLocationAlwaysAndWhenInUseUsageDescription` | 利用目的の文言（上のブロックに含まれています） |
| 実行時の権限リクエスト | 「使用中のみ」の許可直後に `CLLocationManager.requestAlwaysAuthorization()` を一度（アプリが直接） |

```swift
func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    if manager.authorizationStatus == .authorizedWhenInUse {
        manager.requestAlwaysAuthorization()   // iOS はこのダイアログをアプリごとに一度だけ表示します
    }
}
```

> 「常に」は SDK からはリクエストしません。拒否されても SDK は開始を妨げません — iOS 27.2 以降でフロアを検出できない
> だけなので、設定アプリへ案内してください。
>
> ⚠️ **`UIBackgroundModes` に `bluetooth-central` を追加しないでください。** SDK はバックグラウンドで測位を止めるため
> このモードは使われず、App Store 審査で未使用のバックグラウンドモード（2.5.4）として却下される可能性があります。
> 審査メモには「常に」を求める理由（iOS 27.2 からビーコン領域の監視に必要）を書いておいてください。

---

## Step 2: SDK の初期化

アプリ起動時に 1 回呼び出します。キーを検証し、バックエンドへの到達を確認し、
テナント設定を受け取ります。

```swift
import OneS1ght

try await OneS1ght.initialize(sdkKey: "ock_sdk_…")
```

> アプリが渡すキーはこれ一つだけです。測位と地図に必要な残りのキーは**コンソールが配信します** —
> アプリに埋め込む必要はなく、値を変更してもアプリを再配布する必要はありません。
> 統合管理者がコンソールで設定します。

⚠️ `initialize` は建物・フロアを**取得しません**。空間の選択は別ステップ（Step 5）です —
どのフロアを使うかはアプリだけが知っているためです。

**想定されるログ**

```
[I1001] verify 通過 (tenant: YOUR_TENANT) — tenant=YOUR_TENANT
```

### 端末の対応可否を先に確認

```swift
switch OneS1ght.deviceAvailability {
case .available:          break   // UWB 測位
case .osVersionTooLow,
     .deviceNotSupported: break   // BLE 測位 — Bluetooth の権限は begin() 時に iOS が要求（Step 6「BLE 測位」）
@unknown default:         break
}
```

throw せず `initialize` の前でも呼べるため、ネットワークにアクセスする前に案内 UI を
分岐できます。

⚠️ **UWB 測位を基準にした結果です。** `.available` でなくても、コンソールに BLE デバイスが登録されていれば `begin()` は
BLE で測位します — この値で測位画面を塞がないでください。

---

## Step 3: 権限

### 位置情報の権限 — SDK が要求します

UWB セッションには位置情報の権限（と正確な位置情報）が必要です。**`begin()` がエンジンを起動するとき、
SDK が「使用中のみ」の権限と正確な位置情報を自ら要求します** — そのためにアプリ側で `CLLocationManager` を呼ぶ
必要はありません。Nearby Interaction は下記の `OneS1ght.requestPermission()` で要求します。**iOS 27.2 以降では
「常に」をアプリが自ら要求する必要があります** — Step 1 の「iOS 27.2 以降」の節を参照してください。アプリは
Step 1 の Info.plist キー 5 つも入れる必要があります。

⚠️ `NSLocationWhenInUseUsageDescription` が無いと、iOS は要求を応答なしで無視します。SDK はこのキーを
先に確認し、無ければ待ち続けずに開始を取りやめ、`E2003`（`Info.plist missing …`）を出力します。

ユーザーが位置情報を拒否すると測位は開始されません — `E2003` が出力され、セッションが閉じて `onStopped`
が `.engineFailed` で呼ばれます（Step 6）。設定アプリへ誘導したあと、`begin()` を再度呼んでください。

### Nearby Interaction の権限

```swift
switch await OneS1ght.requestPermission() {
case .authorized:  break
case .denied:      showSettingsGuide()      // 再要求は不可 — 設定アプリへ誘導
case .unsupported: break                    // UWB を使えない端末 — BLE 測位（Step 6「BLE 測位」）
@unknown default:  break
}
```

⚠️ **呼び出した時点でシステムのダイアログが表示されます。** NearbyInteraction には
状態のみを読み取る API がなく、確認と要求を分離できません。SDK はタイミングを決めない
ため、アプリのフローに合う場所で呼び出してください。

⚠️ 一度拒否されると、**アプリから再度尋ねることはできません。** 設定アプリへ誘導してください。

```swift
UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
```

---

## Step 4: プロフィール

サーバーが `profileId` を発行します。**アプリで保存して再利用してください** —
訪問・動線データはこのキーに紐づきます。

```swift
// ⚠️ `savedProfileId ?? (try await ...)` はコンパイルできません —
//    `??` の右辺は autoclosure のため try/await を含められません。
let profileId: String
if let saved = savedProfileId {
    profileId = saved
} else {
    profileId = try await OneS1ght.createProfile([
        "gender":   "F",
        "ageBand":  "20s",        // 正確な年齢ではなく年代
        "interest": "cosmetics",
    ])
}
OneS1ght.identify(profileId: profileId)
```

貴社の会員 ID が OneS1ght に送られることはありません。送られるのは `profileId` のみで、
その対応関係は貴社のみが保持します。`identify` は `initialize` の前でも後でも呼べます。

⚠️ 年齢は**年代**で入力することを推奨します。性別・正確な年齢・関心事・動線が組み合わ
さると再識別の可能性が生じます。

| 関数 | 用途 |
|---|---|
| `createProfile(_:)` | 作成 — `profileId` を返す |
| `fetchProfile(_:)` | 属性の取得 |
| `replaceProfile(_:attributes:)` | 属性の**全**置換 — 渡さなかった属性は削除されます |
| `deleteProfile(_:)` | 削除 |
| `identify(profileId:)` | 紐づけ — 測位前に必須 |

---

## Step 5: 空間の選択（任意）

省略できます。更新済みのロケーターは BLE で自分のフロアを知らせるため、エンジンは `begin()` の 1〜2 秒後に
フロアを自ら見つけます。人がフロアを選ぶ必要がある場合や、測位前に地図を描きたい場合だけ指定してください。

```swift
let buildings = try await OneS1ght.buildings()
let floors    = try await OneS1ght.floors(buildingId: buildings[0].id)

try await OneS1ght.setFloorMap(floors[0], buildingId: buildings[0].id)
```

`setFloorMap` はロケーター・UWB セッション ID・ゾーンを取得してエンジンに注入します。
実行中に再度呼び出すとフロアが切り替わり、セッションはそのまま維持されます。
初回は `buildingId` を一緒に渡してください — 以降は省略すると直前の建物を使います。どちらも無い場合は
`SdkError.floorNotSet`（`E3001`）を投げ、現在のフロアはそのまま残ります。`setFloorMap(nil)` はフロアを解除します。

### エンジンが見つけたフロアに追従する

```swift
let session = try OneS1ght.floorSession()
session.onFloorDetected = { floorId in
    guard let floorId else { return }              // nil = フロアを見失った
    // floorId は Floor.id と同じ値 — そのフロアを描画するか setFloorMap する。
}
```

⚠️ フロアを切り替えるために測位を止め**ないでください。** 実行中の `setFloorMap` は安全でセッションを
維持します — 止めるとエンジンがロケーターを最初から探し直します。

### 地図の描画

```swift
let floor = try await OneS1ght.floor(buildingId: buildings[0].id, floorId: floors[0].id)
mapView.setBackground(floor.image,
                      bounds: (floor.minX, floor.minY, floor.maxX, floor.maxY))
```

⚠️ `floors(buildingId:)` は一覧を軽く保つため `image == nil` で返します。描画するフロアのみ単体で
取得してください。図面はキャッシュされ、コンソールで図面が変わると（`.planChanged`）破棄されます。

**想定されるログ**

```
[I3001] 階設定をロード: ロケーター 4台 · エリア 3件 (floor 9f3a1c2e…) — building=B1 floor=9f3a1c2e-… locators=4 zones=3
```

不足しているものがある場合はコードが代わりに出力されます。

```
[E3003] 층에 UWB 세션 없음 — floor=9f3a1c2e-…
```

> 専用の文言を持たないコード（ほとんどの `E` コードと、`I4001` など一部の `I` コード）は組み込みの要約を出力しますが、
> この要約は**韓国語のみ**です — `setLanguage(_:)` では変わりません。文言ではなく `[コード]` で判別してください。

---

## Step 6: 測位の開始

```swift
let session = try OneS1ght.floorSession()

session.onZoneEnter = { zone in showCoupon(zone) }
session.onZoneExit  = { zone in hideCoupon(zone) }
session.onZoneDwell = { zone, seconds in … }
session.onPosition  = { coord in mapView.moveMarker(coord) }
session.onTriggers  = { zoneId, triggers in handle(triggers) }
session.onStopped   = { reason in
    switch reason {
    case .ended:        break
    case .engineFailed: showRetry()   // 原因（権限・Bluetooth）を解消して begin() を再度呼ぶ
    @unknown default:   break
    }
}

try await session.begin()
…
await session.end()
```

`floorSession()` は常に同じインスタンスを返します — UWB 無線・判定エンジン・座標バッファ
は端末ごとに 1 つのため、セッションが複数あると物理的に競合します。

エンジンが自ら停止すると、SDK が再起動します（3・10・30 秒後、アプリが画面に表示されている間のみ）。
それでも戻らない場合や、人が解消すべき原因（位置情報の権限・Bluetooth・ライセンス）の場合は、SDK が
**セッションを閉じます** — `isRunning` が `false` になり `onStopped(.engineFailed)` が呼ばれるため、
`begin()` を再度呼べます。

`onZoneDwell` はゾーンの `dwellSeconds` が経過すると訪問ごとに 1 回届きます。`dwellSeconds` の無い
ゾーンは入退出のみです。

### 一時停止は終了ではありません

```swift
session.pause()      // 表示・収集だけを止める — エンジンは動き続ける
session.resume()
session.isPaused
```

| | `pause()` | `end()` |
|---|---|---|
| 座標コールバック | 停止 | 停止 |
| ゾーン入退出 | 停止 | 停止 |
| サーバー送信 | 停止 | 残りを送信して停止 |
| エンジン・フロア・ロケーター | **維持** | 解放 |
| 再開のコスト | 即時 | ロケーターを最初から探す |

「少しの間、自分の位置を隠す」には `pause()` を使います。`end()` は空間を離れるときに使います。
一時停止はバックグラウンドに行って戻っても維持され、`resume()`・`end()`・`begin()` でのみ解除されます。
再開すると判定状態をクリアするため、停止中に出たゾーンの古い退出イベントは届きません。

### コンソールの変更を受け取る

```swift
session.onConfigChanged = { change in
    switch change {
    case .zonesChanged, .resyncNeeded: Task { await OneS1ght.refreshZones() }
    case .planChanged:                 reloadPlan()
    case .rulesChanged, .sdkConfigChanged: break
    @unknown default:                  break
    }
}
```

リアルタイム接続は**フロアを指定しているか、測位中の間**つながっています。連続して届いたら 1 秒ほど
まとめてから再取得してください — ゾーンを取り直すたびに判定が最初から始まります。

**想定されるログ**

```
[I4001] 측위 시작 — visitor=v-20260820-001
🎯 IN  · 化粧品
座標 240件を送信 → サーバー accepted 240
```

### BLE 測位

UWB を使えない端末（iOS 27 未満、または UWB 非対応）では、`begin()` はコンソール（**スペーススタジオ** → **BLE** タブ）に
登録された BLE デバイスで測位します。使える登録デバイスがなければ、従来どおり `SdkError.osVersionTooLow`（`E2001`）・
`SdkError.deviceNotSupported`（`E2002`）を throw します。UWB を使える端末は、BLE デバイスが登録されていても UWB で測位します。

| 項目 | BLE 測位 |
|---|---|
| フロア | フロアごとに指定したマスターデバイスを基準にフロアを見つけ、`onFloorDetected` で通知。登録デバイスが 20 秒間受信されないと `nil` |
| 座標 | そのフロアの電波マップとスマートフォンのモーションセンサーで計算し `onPosition` へ — UWB と同じフロアローカルのメートル、`z` は 0、立ち止まっている間も同じ座標が続けて届く |
| 電波マップのないフロア | フロアのみ通知し、座標はなし（`E3010`） |
| ゾーンイベント | 発生しない（`onZoneEnter` ・ `onZoneExit` ・ `onZoneDwell` ・ `onTriggers`） |
| `pause()` | 座標のみ停止 — `resume()` ですぐに再開 |
| バックグラウンド | 測位を停止し、フォアグラウンドに戻ると再開（UWB と同じ） |
| コンソールの変更 | BLE デバイス ・ マスター ・ 電波マップを変更すると、アプリを再起動しなくても反映 |

BLE 測位が使うのは Bluetooth の権限だけです（位置情報 ・ Nearby Interaction の権限は要求しません）。権限ダイアログは
`begin()` が BLE スキャンを開始するときに iOS が表示します。このような端末では `requestPermission()` はダイアログなしで
`.unsupported` を返し、`deviceAvailability` も UWB を基準にした結果なので、この 2 つの値で測位画面を塞がないでください。
Info.plist に `NSBluetoothAlwaysUsageDescription` がないと、SDK はスキャンを開始せず `E2003`（コンテキスト
`reason=info_plist_missing`）を記録します — アプリは終了しません。

`begin()` が戻った後に BLE スキャンを開始できないと、セッションを閉じます — `onStopped(.engineFailed)` が届き、Bluetooth
権限の拒否 ・ Info.plist キーの欠落 `E2003` ・ Bluetooth オフ `E2004` が記録されます。原因を解消してから `begin()` を呼び直してください。

---

## 主な API

| 区分 | API |
|---|---|
| 初期化 | `initialize(sdkKey:baseURL:)` · `requestPermission()` · `reset()` · `defaultBaseURL` |
| プロフィール | `createProfile(_:)` · `fetchProfile(_:)` · `replaceProfile(_:attributes:)` · `deleteProfile(_:)` · `identify(profileId:)` |
| 空間取得 | `buildings()` · `building(id:)` · `floors(buildingId:)` · `floor(buildingId:floorId:)` · `zones(buildingId:floorId:)` · `zone(buildingId:floorId:zoneId:)` · `locators(buildingId:floorId:)` |
| フロア指定 | `setFloorMap(_:buildingId:)` · `refreshZones()` |
| 測位 | `floorSession()` → `begin()` · `end()` · `pause()` · `resume()` · `isPaused` · `isRunning` |
| セッションコールバック | `onZoneEnter` · `onZoneExit` · `onZoneDwell` · `onPosition` · `onTriggers` · `onFloorDetected` · `onStopped` · `onConfigChanged` |
| バッファ | `uploadPendingPositions()` · `discardPendingPositions()` |
| 状態 | `isInitialized` · `isDeviceAvailable` · `deviceAvailability` · `onDebugLog` · `setLanguage(_:)` · `sdkVersion` |
| コンソール提供値 | `googleMapKey` |

⚠️ `discardPendingPositions()` はバッファ内の座標を**送信せずに破棄します。** 送信は
`uploadPendingPositions()` です。

⚠️ アプリが直接扱うコンソール値は `googleMapKey` の一つだけです。測位ライセンスと空間
サービスのアドレスは SDK 内部でのみ使用し、外部には公開しません — アプリが知る必要も、
扱う理由もありません。

0.1.24 以降に変わった旧名（`floor(_:_:)`・`permissions()`・`send()`・`empty()`・`getProfile`・`putProfile`・
`setFloorMap(_:buildingID:)`・`Trigger.trigger_id` …）は deprecated 警告が出るだけで、そのままコンパイル
できます — [CHANGELOG](CHANGELOG.md) を参照してください。

### SDK の enum を switch するとき

SDK の enum はマイナーリリースでケースが増えることがあります。`ConfigChange`・`SdkErrorCode`・`ZoneEvent`・
`FloorSession.StopReason`・`PermissionStatus`・`OneS1ght.DeviceAvailability`・`LogLevel` を switch するときは
`@unknown default` を置いてください — 新しいケースでビルドが壊れません。

```swift
switch change {                 // ConfigChange
case .zonesChanged, .resyncNeeded: Task { await OneS1ght.refreshZones() }
case .planChanged:                 reloadPlan()
case .rulesChanged, .sdkConfigChanged: break
@unknown default:                  break    // 後から増えたケースはビルドを壊さずここに来る
}
```

無い場合、網羅的な `switch` は新しいケースでコンパイルエラーになります。

---

## 付録

### データの流れ

```
initialize ─→ begin ─→ [UWB 座標] ─┬─→ onPosition            (アプリ)
                                    ├─→ バッファ → サーバー   (バッチ)
                                    └─→ ゾーン判定 ─┬─→ onZoneEnter/Exit
                                                    └─→ サーバー → onTriggers
```

`onZoneEnter` は端末上の判定直後に発火します。`onTriggers` はサーバー応答後に届くため、
ネットワークが切断されている場合は前者のみ届きます。

### ゾーン判定はどこで行われるか

測位エンジンは、起動時に空間サービスから取得した**自身のジオフェンス**で入退出を判定します。
`zones(buildingId:floorId:)` で取得するゾーンは名前・ID の対応付け用で、コンソールで判定パラメータを
変えても判定は変わりません。

SDK は `refreshZones()` のたびにゾーンの集合が実際に変わったか（追加・削除・描き直し）を確認し、変わった
ときだけエンジンに読み直させます。エンジンが再起動するため、**座標が 1 秒ほど途切れます。** その間隔を
「信号断」として扱う UI がある場合は、猶予をそれより長くしてください。

### バッチ送信

| トリガー | 値 |
|---|---|
| 件数 | 300 件（バッファが達した時点） |
| 間隔 | 60 秒（失敗した送信もこのとき再送） |
| バックグラウンド移行 | 測位停止 + 残りを送信 |
| `end()` | 残りを送信 |

⚠️ iOS の UWB ・ BLE 測位は**フォアグラウンド専用**です。バックグラウンドでは測位が停止し、復帰時に
再開されます — プラットフォームの制約であり回避できません。

⚠️ バッファはメモリ上にあります。アプリが強制終了されると未送信の座標は失われます。

---

## トラブルシューティング

すべての失敗にはコードが付きます。お問い合わせの際に併せてお知らせください。

| 症状 | コード | 最初に確認すること |
|---|---|---|
| アプリは動くが座標が出ない | `E3007` · `E3003` · `E4002` | フロア検出(BLE) → UWB セッション → ロケーター配置 |
| 空間一覧が空で `floor()` が `notInitialized` | `E1007` | コンソールの測位キー設定、`/config` への到達 |
| ゾーンイベントが発火しない | `E3004` · `E3009` | コンソールにゾーンがあるか、ゾーン名がエンジンのエリアと一致するか |
| データが別のフロアに蓄積される | `E3008` | エンジンのフロアとコンソールのフロアが異なる |
| 特定の端末でのみ動作しない | `E2001` · `E2002` | iOS 27 / iPhone 12 以降か、そうでなければコンソールに BLE デバイスが登録されているか |
| BLE 測位でフロアだけ出て座標が出ない | `E3010` | そのフロアの電波マップ（コンソールのスペーススタジオ → BLE タブ） |
| `begin()` 直後に測位が閉じる | `E2003` · `E2004` | 位置情報・Bluetooth の権限、Bluetooth のオン、Info.plist キー |
| 連携直後に 401 | `E1002` | キーの状態・環境（production/development） |
| コンソールにデータが表示されない | `E5001` · `E5006` | ネットワーク → バッチ間隔 |

| コード | 意味 |
|---|---|
| `E1001` | SDK が未初期化 |
| `E1002` | SDK キーが無効または失効 |
| `E1003` | テナントで測位が無効 |
| `E1004` | プロフィール未連携 |
| `E1007` | 測位キーを取得できない（コンソールに無い・取得失敗・測位エンジンが拒否） |
| `E2001` | iOS バージョン不足 |
| `E2002` | 測位非対応端末（UWB 無し、または Bluetooth 非対応） |
| `E2003` | 測位権限が拒否された（または Info.plist キーが無い） |
| `E2004` | Bluetooth がオフ |
| `E3001` | 建物なしで `setFloorMap(floor)` を呼んだ（`SdkError.floorNotSet`）。フロアなしでの開始は通常経路のため送らない |
| `E3002` | フロアにロケーターがない |
| `E3003` | フロアに UWB セッションがない |
| `E3004` | フロアにゾーンがない |
| `E3006` | ロケーターの取得に失敗 — 地図はそのまま開く |
| `E3007` | フロア未検出（BLE）— iOS 27.2 以降なら位置情報「常に」を確認 |
| `E3008` | エンジンのフロアとコンソールのフロアが不一致 |
| `E3009` | エンジンのエリア名に合うコンソールのゾーンがない |
| `E3010` | フロアに使える BLE 電波マップがない — フロアのみ通知（コンテキスト `reason`） |
| `E3011` | BLE デバイスを確認できない — 同じデバイス名を複数のデバイスが発信（コンテキスト `ids=<n>`）、または信号が電波マップと食い違い続ける（コンテキスト `reason=outlier`）。そのデバイスはセッション中使わない（食い違うデバイスは座標計算からのみ除外） |
| `E4001` | UWB セッション失敗 / エンジン停止 |
| `E4002` | 座標が算出されない |
| `E4003` | 一部のロケーターが受信できない — **WARN、測位は継続します** |
| `E4004` | エリア判定に失敗（その回のみ） |
| `E5001` | ネットワーク失敗 |
| `E5002` | サーバーエラー |
| `E5003` | リクエスト形式の不一致 |
| `E5004` | 権限のないリソースへのアクセス |
| `E5005` | レスポンスの解析失敗 |
| `E5006` | 未送信の座標が失われた |

エラーはコンソールのログ分析にも送られるため、テナント管理者はアプリを介さずに確認
できます。

### 開発中に SDK ログを見る

```swift
OneS1ght.onDebugLog = { level, line in print("[\(level)] \(line)") }
```

⚠️ 本番環境では登録しないことを推奨します。

---

## ライセンス

OneS1ght SDK は、OneCheck Inc. とサービス契約を締結した OneS1ght のお客様に使用が許諾される
プロプライエタリソフトウェアです。全文は [LICENSE](LICENSE) をご覧ください。SDK に同梱される、
または SDK が利用するサードパーティ製コンポーネントは、それぞれのライセンスに従います。

---

## お問い合わせ

onesight-support@onecheck.co.kr
