# Prompts Library

## Purpose

このフォルダーは、Message Center レポート生成を繰り返し実行するための prompt file を管理します。

## Scope

- `workspace`
- リポジトリ固有の運用（Message Center レポート更新）

## Cadence

- 新しいレポート実行フローを追加したとき
- 実行引数や出力先の運用ルールを変更したとき
- 参照パス変更（移動/改名）が発生したとき

## Exit Criteria

- 各 `*.prompt.md` が単一目的である
- 参照リンクが実在パスを指している
- 常時ルールは prompt ではなく instructions または skill に置かれている
- 重複ルールがなく、同じ判断基準は1箇所に集約されている

## Files

- `generate-message-center-report-api.prompt.md`: Graph API 版レポート更新
- `generate-message-center-report-mcp.prompt.md`: MCP 版レポート更新
