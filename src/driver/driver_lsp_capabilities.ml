open Driver_lsp_json

(* What the server advertises at initialize. Only features that work
   are listed; the client checks for these to spot a stale binary. *)

let capabilities =
  JObj
    [
      ("positionEncoding", JStr "utf-16");
      ( "textDocumentSync",
        JObj
          [
            ("openClose", JBool true);
            (* Incremental: range edits applied to the stored
               document. A change without a range still replaces
               the whole text, so full-sync clients keep working. *)
            ("change", JNum 2.0);
            ("save", JObj [ ("includeText", JBool false) ]);
          ] );
      ("documentFormattingProvider", JBool true);
      ("documentRangeFormattingProvider", JBool true);
      ( "documentOnTypeFormattingProvider",
        JObj
          [
            ("firstTriggerCharacter", JStr "\n");
            ("moreTriggerCharacter", JArr [ JStr "}" ]);
          ] );
      ("hoverProvider", JBool true);
      ("definitionProvider", JBool true);
      ("typeDefinitionProvider", JBool true);
      ("referencesProvider", JBool true);
      ("renameProvider", JObj [ ("prepareProvider", JBool true) ]);
      ( "completionProvider",
        JObj
          [
            ( "triggerCharacters",
              JArr
                [
                  JStr ".";
                  (* Path drilling inside @import("...") and
                     va.toml path values; the server returns
                     nothing for [/] in ordinary code. *)
                  JStr "/";
                  JStr "\"";
                  JStr "@";
                  JStr "#";
                  JStr "(";
                  JStr ",";
                  JStr "{";
                ] );
            ("resolveProvider", JBool true);
          ] );
      ( "signatureHelpProvider",
        JObj
          [
            ("triggerCharacters", JArr [ JStr "("; JStr "," ]);
            ("retriggerCharacters", JArr [ JStr "," ]);
          ] );
      ("documentSymbolProvider", JBool true);
      ("inlayHintProvider", JBool true);
      ("workspaceSymbolProvider", JBool true);
      ("documentHighlightProvider", JBool true);
      ("foldingRangeProvider", JBool true);
      ("selectionRangeProvider", JBool true);
      ( "semanticTokensProvider",
        JObj
          [
            ("legend", Driver_lsp_semantic.legend_json);
            ("full", JObj [ ("delta", JBool true) ]);
            ("range", JBool true);
          ] );
      ( "codeActionProvider",
        JObj
          [
            ( "codeActionKinds",
              JArr
                [
                  JStr "quickfix";
                  JStr "refactor";
                  JStr "refactor.extract";
                  JStr "refactor.inline";
                  JStr "source.fixAll";
                  JStr "source.format";
                  JStr "source.organizeImports";
                ] );
            ("resolveProvider", JBool false);
          ] );
      ("callHierarchyProvider", JBool true);
      ("declarationProvider", JBool true);
      ("implementationProvider", JBool true);
      ("documentLinkProvider", JObj [ ("resolveProvider", JBool false) ]);
      ("codeLensProvider", JObj [ ("resolveProvider", JBool true) ]);
      ( "workspace",
        JObj
          [
            ( "workspaceFolders",
              JObj
                [
                  ("supported", JBool true); ("changeNotifications", JBool true);
                ] );
            (* Renaming a .va file in the explorer asks the server
               first, so import strings and manifest entries that
               name the file move with it. *)
            ( "fileOperations",
              JObj
                [
                  ( "willRename",
                    JObj
                      [
                        ( "filters",
                          JArr
                            [
                              JObj
                                [
                                  ("scheme", JStr "file");
                                  ("pattern", JObj [ ("glob", JStr "**/*.va") ]);
                                ];
                            ] );
                      ] );
                ] );
          ] );
    ]
