# airpods-native 日本語ガイド

[English](README.md) · [Swiftのサンプル](Examples/Reader) · [MITライセンス](LICENSE)

AirPodsの加速度と角速度をMacで取得し、機器時刻を使って6軸のCSVにまとめるSwiftパッケージとコマンドラインツールです。配信の途切れや、指定した周期と実際の周期の違いも調べられます。

macOS 14以降、Swift tools 5.9以降が対象です。Bluetoothからの直接取得には非公開の仕組みを使い、実機で確認した組み合わせはmacOS 27とAirPods Pro 3です。OSやファームウェアによっては動作しません。Appleとは独立した研究用プロジェクトです。ファームウェアの変更は不要です。

## 実機なしで試す

XcodeまたはCommand Line Toolsを用意し、ターミナルで実行します。ここではセンサーの許可は不要です。

```sh
git clone --branch v0.1.0 https://github.com/kimmi0815/airpods-native.git
cd airpods-native
swift run pod-probe pair-imu Examples/synthetic.ndjson
swift run pod-probe bracket-imu Examples/synthetic.ndjson --max-span-us=3750
```

合成データ6件のうち、時刻が一致するのは10,000 µsと15,000 µsの2組です。後者のコマンドでは、13,750 µsのジャイロに対して前後の加速度も取り出せます。補間は行いません。標準出力にCSV、標準エラーに集計が出ます。

## Swiftアプリに組み込む

Xcodeでパッケージ依存関係に `https://github.com/kimmi0815/airpods-native.git` を追加し、製品 **airpods-native** を選びます。[Package.swiftの例](Examples/Reader/Package.swift)と[読み込み処理](Examples/Reader/Sources/Reader/main.swift)を参照してください。次のコマンドで公開版を取得し、別プロジェクトから読み込めます。

```sh
swift run --package-path Examples/Reader Reader "$PWD/Examples/synthetic.ndjson"
```

- `PodSensors` は記録の検算、時刻合わせ、Core Motionの取得を担当します。
- `AirPodsNative` は直接取得と実効レートの監視に使います。接続ごとに時刻照合器と周期監視器を作り直してください。
- 生のXYZ値はカウント、機器時刻はマイクロ秒、Macの受信時刻は起動からの秒数です。加速度と角速度の2系列から、左右の耳は区別できません。

## 実機から取得する

Python 3とMacの開発ツールが必要です。自分のAirPods Pro 3を1組だけ接続します。まずは次の手順でローカル用アプリを作り、Core Motionで5秒間計測します。許可画面が出たら内容を確認してください。

```sh
swift build -c release
app="$PWD/.build/PodProbe.app"
scripts/bundle-probe.sh .build/release/pod-probe "$app"
mkdir -p -m 700 Captures
scripts/run-probe.sh "$app" "$PWD/Captures/motion" coremotion 5
cat Captures/motion.status
```

`frames` が1以上なら取得できています。独自アプリで必要な使用目的の記載は [Info.plist](Resources/Info.plist) を参照してください。

**次の直接取得ではBluetoothを再接続するため、音声が一時的に途切れます。** 通話や再生を終えてから実行し、復旧処理の終了まで待ってください。ここで紹介したモーション計測ではマイクを使いません。

```sh
scripts/record-imu.sh "$app" "$PWD/Captures/run1" 10 400 both 50
cat Captures/run1/recovery-status.txt
.build/release/pod-probe export-imu Captures/run1/raw.out > Captures/run1/imu.csv
```

10秒間、加速度400 Hzと角速度50 Hzを要求する例です。毎回新しい保存先を指定します。実際の配信周期や件数、停止結果は `raw.status` で確認します。復旧に失敗した場合は手動で再接続し、システム設定のサウンドで入出力を確認してください。

連続取得は `scripts/stream-imu.sh "$app" 400 50 > Captures/live.ndjson` で始め、`stop` と入力してReturnで終了します。Swiftから直接呼ぶ場合はメインスレッドで同期実行し、再接続を使う場合は呼び出し側で音声経路を復旧してください。

音声を扱う実験には別途マイクの許可と録音対象者の同意が必要です。録音、センサー記録、端末情報を含むログは手元に保管し、Issueには合成データを使ってください。口パクの単語認識や文字入力はこのリリースに含みません。

接続処理の一部はAndy Gao氏の[AirPointer](https://github.com/musubipapi/airpointer)を移植しました。[原著作権表示とライセンス](ThirdParty/AirPointer-LICENSE)
