# Message Center レポート: Graph 版と MCP 版の比較

## 結論

同じ Microsoft 365 Message Center の管理者向け HTML レポートを作るが、**取得経路**と**運用の置き方**が異なる。

- **Graph 版**: Microsoft Graph API を直接呼び出す、最も単純で追跡しやすい方式
- **MCP 版**: Microsoft MCP Server for Enterprise を経由して Graph を呼び出す、Copilot / VS Code 連携に寄せた方式

**報告の言い方**としては、

- Graph 版は「確実性と切り分けやすさを優先した実装」
- MCP 版は「再利用性と Copilot 連携を優先した実装」

と整理すると伝わりやすい。

## ひと目で分かる比較

| 観点 | Graph 版 | MCP 版 |
| --- | --- | --- |
| 目的 | 直接取得して安定運用 | MCP 経由で再利用性を高める |
| 取得方法 | Microsoft Graph API を直接呼ぶ | MCP Server for Enterprise 経由で Graph を呼ぶ |
| 実装の単純さ | 高い | やや複雑 |
| 障害切り分け | しやすい | MCP 層を含むため一段増える |
| Copilot / VS Code 連携 | 個別実装が必要 | 標準連携に乗せやすい |
| 展開のしやすさ | 個人・小規模運用向き | チーム・標準化向き |
| 将来の拡張 | スクリプト単体で拡張 | MCP の他ツールと組み合わせやすい |

## PowerShell 必須か

現状のこの資産では、**どちらも PowerShell が必須**。

- Graph 版は PowerShell スクリプトで Graph API を直接呼ぶ
- MCP 版も PowerShell スクリプトで MCP 経由の取得と HTML 生成を行う

つまり、違いは PowerShell の有無ではなく、**PowerShell の中で何を呼んでいるか** にある。

補足すると、MCP 版は「MCP を使うために PowerShell が必要」というより、**今の実装が PowerShell ベースだから PowerShell が必要**という整理が正確。

## 気づき: 権限の見え方が違う

今回の検証では、**グローバル閲覧者相当のアカウントでも MCP 経由では情報を取得できる一方、Graph 直呼びでは権限不足で失敗することがあった**。

ここで重要なのは、権限を迂回しているという意味ではなく、**実行経路と同意・認証の見え方が違うため、同じアカウントでも結果が変わる** という点。

- Graph 直取得は、呼び出し主体の権限が前面に出るため、足りない場合はそのまま失敗しやすい
- MCP 経由は、Copilot / MCP の接続経路を通すため、利用者から見ると同じ操作でも通り方が異なる
- その結果、Graph では止まった操作が MCP では通るケースがあった

報告上は、「MCP は権限を無視する」のではなく、**Copilot 経由の実行経路で取得できる範囲が広がって見えた** と表現するのが安全

## 使いどころ

### Graph 版が向く場面

- 単独で安定して動かしたい
- 取得ロジックを細かく追いたい
- 認証やページングなどを自前で明示的に制御したい
- トラブルシュートを優先したい

### MCP 版が向く場面

- Copilot や VS Code から自然に使いたい
- 企業標準の MCP 接続に寄せたい
- 将来的に他の MCP ツールとまとめて扱いたい
- 再利用可能な資産としてチームに展開したい

## 実務上の結論

- 「まず確実に動かす」なら Graph 版
- 「Copilot 前提で再利用する」なら MCP 版
- 「PowerShell をなくしたい」わけではなく、今の資産では両方とも PowerShell 前提

## 報告向けの要約

Graph 版は Microsoft Graph API を直接使うため実装がシンプルで、検証や障害切り分けに強い。MCP 版は Microsoft MCP Server for Enterprise を経由するため、Copilot や VS Code と連携しやすく、将来の再利用や標準化に向いている。どちらも同じレポートを出せるが、前者は運用の確実性、後者は組織内展開のしやすさに優れる。

今回の検証では、グローバル閲覧者相当のアカウントでも MCP 経由では取得できた一方、Graph 直取得では権限不足になるケースがあった。したがって、MCP 版は単なる取得手段の違いだけでなく、Copilot 経由の実行経路を使える点が実運用上の差分になる。

## 短い報告文

Graph 版は Microsoft Graph API を直接呼ぶ実装で、単純かつ切り分けやすい。一方、MCP 版は Microsoft MCP Server for Enterprise を経由するため、Copilot や VS Code との連携、将来の再利用性に優れる。現状はいずれも PowerShell ベースで実装しており、違いは PowerShell の有無ではなく、取得経路と運用の置き方にある。
