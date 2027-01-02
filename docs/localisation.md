# The app's words in Japanese, and how English and Japanese go together

The app speaks English and Japanese. The Japanese is no translation of words: read what the screen is for, then write
what a good Japanese iPhone app would say there. If a sentence sounds translated, throw it away and write it anew.

## How it should sound

- **Buttons, menu entries, titles, setting names:** nouns or short verbs, no です・ます, no full stop. "Add an account" →
  「アカウントを追加」, "Try again" → 「再試行」, "Discard" → 「破棄」, "Delete post" → 「投稿を削除」, "Restore the default order" →
  「初期設定の順番に戻す」.
- **Explanations and messages:** short です・ます sentences with 「。」. One thought each. Say what happened and what one can
  do: 「どのリレーにも届きませんでした。もう一度送れます。」
- **Questions in dialogs:** 「この投稿を削除しますか？」, and the button names the action (「削除」), never 「はい／いいえ」.
- **What goes on** ends in 「中」 or 「…」: 「読み込み中」, 「アドレスを確認中…」.
- **No 「あなた」「あなたの」.** Japanese leaves it out, or says 「自分の」. "Your relays" → 「自分のリレー」. "Your signer" →
  「署名アプリ」.
- **「さん」** after a person's name in a sentence where they do or get something (「%@さんに100 satsを送りました」), and nowhere
  else: not in titles, labels, buttons and lists, and never after 「@name」. Several people in one sentence get it one by one
  (「Aさん、Bさんに送れませんでした」).
- **No stiff or translated phrases:** not 「〜することができます」 but 「〜できます」; not 「〜を行う」 but the verb; not
  「〜されました」 in a row; not 「この電話」 or 「このデバイス」 but 「このiPhone」; not 「それは」「それらは」 at the start. No passive
  where somebody does it, and a sentence says who does what: 「このアカウントから送るものは、先に署名アプリへ渡して署名します」.
- **Things do not speak like people.** "The signer answers" → 「署名アプリから応答がありました」, "The relay did not answer" →
  「リレーから応答がありません」.
- **Dialogs and errors stay calm:** no 「！」, no 「申し訳ありません」, no 「失敗しました」 when a plain 「送れませんでした」 says it.
- **What becomes of keys, money and private things is said exactly**, even where that takes a sentence more. What cannot be
  got back is 「元に戻せません」, and a sentence that says when something leaves the phone names every way it does.
- **A reason** is 「〜ため」: 「このiPhoneに保存できなかったため、送っていません。」 Wrong input is answered with what to enter:
  「30文字以内で入力してください。」
- **What was looked for and not found** is 「見つかりません」, not 「ありません」: other relays may have it.
- **A button that a sentence speaks of** stands there word for word in 「」: 「リレーで検索」, 「投稿」.
- Katakana as iOS writes it, without the last long mark where iOS leaves it out: サーバ, ユーザ, ブラウザ, フォルダ, but
  メニュー, リレー, エラー, プレビュー, ビューア.
- Half-width digits and Latin letters, no space between them and Japanese (「3件」「npubをコピー」). Full-width 「」（）？。、 in
  Japanese text, a half-width colon with a space (「返信先: 」). Units as iOS: 「38 MB」 with a space. Three dots 「…」.
- Counters that work for every number, as the number is not known when the text is written: 投稿 3件, 画像 3枚, リレー 3件, 人
  3人. 「3つ」 reads wrong from ten on. In tight places 「3/8」.
- Long and short forms fit their place: a button in a row, a tab, a badge, the value of a setting and a title between two
  buttons must be short, also at the large text sizes. Look at the screen, not only at the list.
- Names of people, relays, files, what relays say and what people wrote are never translated.

## The words

| English | Japanese | Notes |
| --- | --- | --- |
| Home, Mentions, Messages, Search, Profile (tabs) | ホーム, 通知, メッセージ, 検索, プロフィール | "Mentions" holds replies, reposts, reactions and zaps too, which Japanese apps call 通知 |
| post, note (noun), post (button) | 投稿 | never ノート, ポスト, つぶやき |
| reply, reply to | 返信, 返信先 | |
| repost | リポスト | |
| quote | 引用 | |
| article (NIP-23) | 記事 | never 長文 |
| reaction, react | リアクション, リアクションする | with an emoji, and what is said of all of them |
| like (noun and verb) | いいね, いいねする | only a plain like, the heart: 「%@さんがいいね」 |
| conversation | 会話 | |
| thread (posts one writes one after the other) | スレッド | |
| zap | Zap | 「Zapする」「Zapを送る」, sats: 「100 sats」 |
| compose button (a new post), tab bar | 投稿ボタン, タブバー | |
| Zen mode | ZENモード | nothing but the posts |
| follow, unfollow, following, followers | フォロー, フォローを解除, フォロー中, フォロワー | the people one follows: フォロー中の人, their relays: フォロー先のリレー |
| mute, unmute | ミュート, ミュートを解除 | without an end: 無期限 |
| muted word, words of a timeline or a search | キーワード | never 言葉 |
| text of a post | 本文 | 文章 only for writing in general |
| fold (a post) | 折りたたむ | |
| pin, pinned | 固定, 固定された投稿 | badge 「固定」 |
| protect, protected (a post, NIP-70) | 保護, 保護された投稿 | badge 「保護」 |
| bookmark | ブックマーク | |
| relay | リレー | |
| write relays, read relays, message relays | 書き込み用リレー, 読み取り用リレー, メッセージ用リレー | |
| bootstrap relays, index relay | 初期リレー, 索引用リレー | |
| relay list, follow list | リレーリスト, フォローリスト | |
| relay budget | リレー数の上限 | |
| broadcast (a post again) | 広める | button, with picked relays 「リレー%lld件に広める」 |
| timeline, gap | タイムライン, 抜け | |
| list (of people), starter pack, filter | リスト, スターターパック, フィルタ | the names NIP-51 has for lists stay in explanations |
| new posts, unread | 新しい投稿, 未読 | a count of new ones: 「新着3件」 |
| not sent | 未送信 | no relay took it |
| how a post stands on one relay | 投稿あり, 応答待ち, 応答なし, 投稿なし, 未確認 | it has the post, its answer is waited for, it gave none, it lacks the post, it was not asked |
| load, loading | 読み込む, 読み込み中 | |
| pull down (to refresh) | 下に引っ張る | |
| ask (a relay), ask (a signer, a wallet) | 問い合わせる, 依頼する | not 頼む |
| on this device | このiPhone内 | as iOS says it for files |
| default | 初期設定 | "Revert" to what was saved: 元に戻す |
| paste | ペースト | as in iOS, not 貼り付け |
| signer (remote signer, bunker) | 署名アプリ | NIP-46 stays in explanations for those who know it. It waits for its user: 承認待ち |
| sign, signature | 署名する, 署名 | |
| decrypt, open (a message) | 復号する | |
| private key, public key, Keychain | 秘密鍵, 公開鍵, キーチェーン | nsec, npub as they are |
| read-only account | 閲覧専用のアカウント | |
| sign in | ログイン | |
| who is reading (a relay asks, AUTH) | このアカウントでのログイン | not 閲覧中のアカウント, which is the one being looked at |
| account | アカウント | |
| connect, disconnect | 接続, 接続を解除 | a signer, a wallet, a preview server: 「〜との接続を解除」 |
| connecting, connected | 接続中…, 接続済み | 「接続中」 alone says either |
| wallet, invoice, receipt | ウォレット, 請求書, 領収書 | |
| preview server | プレビューサーバ | |
| upload server | アップロード先のサーバ | |
| push server, bridge | プッシュサーバ, 中継サーバ | the server watches (見張る) relays; the bridge hands on to Apple. Never ゲートウェイ |
| whoever runs a server, whoever may use it | 管理者, 利用者 | |
| picture, video, link preview, link card | 画像, 動画, リンクのプレビュー, リンクカード | |
| a person's picture, header image | アイコン, バナー | in the profile's fields: アイコン画像, バナー画像 |
| the planet that stands for a person, its name | 惑星, 「ゼフィロン-418c」 | the invented word as it is spoken, the number and the letter as they are |
| app icon | アプリアイコン | 「アイコン」 alone is a person's picture |
| content warning | 閲覧注意 | |
| alt text | 代替テキスト, 画像の説明 | badge 「ALT」 |
| draft | 下書き | |
| mobile data, Low Data Mode | モバイルデータ通信, 省データモード | as in iOS |
| diagnostics | 診断 | |
| address (web, relay) | アドレス | NIP-05: 「NIP-05アドレス」 |
| person, people | ユーザ, 人 | 「ユーザ」 in headings and labels, 「人」 in sentences |
| a name of one's own for somebody, "Give a name" | ニックネーム, ニックネームを付ける | 「名前」 is the one they chose, which everybody sees |
| custom emoji | カスタム絵文字 | |
| set (of custom emoji), who made it | セット, 作者 | by itself 「絵文字セット」; emoji of no set: セット以外の絵文字 |
| hashtag | ハッシュタグ | |
| mention (a person in a post) | メンション | the tab "Mentions" is 通知 |
| settings | 設定 | |
| Private key or signer, Reading and data, Mutes and spam (pages of the settings) | 秘密鍵・署名アプリ, 読み込みと通信, ミュートとスパム | a text that sends somebody there names the page in 「」 |
| storage, data use | ストレージ, 通信量 | |
| notification (of iOS) | 通知 | the settings' page "Notifications" is 通知の受け取り方, since the tab is 通知 already |
| Undo, Cancel, Done, Save, Edit, Copy, Share, Open | 取り消す, キャンセル, 完了, 保存, 編集, コピー, 共有, 開く | as in iOS |

Relative times in a row, where they are short: 「たった今」 (under 5 seconds), 「12秒」「5分」「3時間」「2日」, older ones 「12/11」,
with the year 「2025/12/11」. VoiceOver says 「5分前」.

## How it is built

- One String Catalog for the app (`Astrenza/Localizable.xcstrings`) and `InfoPlist.xcstrings` beside it, source language
  English, Japanese complete. A key is the English text.
- **Every text a user can see goes through `Text`, `String(localized:)` or `LocalizedStringResource`.** A `String` handed to
  a view is shown as it is, and so is `Text("a" + "b")`: a long text is one literal over several lines (`"""` with `\`).
- **Never glue a sentence from pieces.** A whole sentence with its placeholders is one entry, so that Japanese can order
  it freely (`%2$@`). Two whole sentences go through `Sentences.joined`: English puts a space between them, Japanese none.
- **Same English, other Japanese:** the text gets a key of its own with the English as its `defaultValue` and a comment,
  such as `conversation.people` (メンバー) beside "People" (ユーザ).
- **Numbers, dates, lists and byte counts** go through `formatted()` or into the text as numbers, both in the user's
  locale. A number that is a name, such as an event kind, goes in as a `String`: no comma belongs there.
- **Plurals** are variations of the entry, in English only ("%lld drafts": one, other). Words that follow
  another number than the first of a text are substitutions ("1 of 8 relays").
- **A comment** says where a text stands or what a placeholder is, wherever the English alone does not.
- **Markdown and links:** `Text("…")` reads both, so a text with an address in it is `Text(verbatim: String(localized: …))`.
- **Not translated:** technical words in the diagnostics such as AUTH and NIP numbers, logs, accessibility identifiers, the
  debug screens, and what the app writes into signed events for servers and signers to read. The debug screens' texts are
  marked "do not translate" and "manual" in the catalog: a Release build does not contain them, and Xcode would take them
  out after each one. A key without any letter, such as `%@%@`, must not be "manual": Xcode makes a Swift name of each
  such key, and the build fails.

**A new text in the app** gets into the catalog when Xcode builds, or after `make build` with `make strings`. Its Japanese
is written by hand in the same change. **A new text in the package** is added by hand as a "manual" entry: no build extracts
it. `String(localized:)` there reads the app's catalog, and the shim for Linux has no `comment:`, so the comment goes into
the catalog. `CatalogTests` fails while a text has no Japanese, has other placeholders in it, or is missing from the
catalog.

The app follows the language iOS has for it: "Language" in the settings leads there, and there is no switch of our own.
The UI tests start the app in English whatever the simulator speaks (`XCUIApplication.inEnglish()`), the scheme runs the
unit tests in English, and `JapaneseUITests` walks through the app in Japanese and fails for a text that stayed English.
