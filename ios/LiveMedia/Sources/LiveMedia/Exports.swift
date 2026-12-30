// アプリは LiveMedia だけを読み込めば、口（LiveMediaCore）も使える。
//
// このモジュールのほかのファイルは、Apple の枠組みに触る薄い層。順番・やり直し・熱・裏と表の判断は LiveMediaCore にある。
// Linux ではコンパイルできないため、中身は `#if os(iOS)` で囲み、Linux の検査では構文と、公式文書の宣言との照合だけを行っている。
@_exported import LiveMediaCore
