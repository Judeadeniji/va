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
            ("change", JNum 1.0);
            ("save", JObj [ ("includeText", JBool false) ]);
          ] );
      ("documentFormattingProvider", JBool true);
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
            ("full", JBool true);
            ("range", JBool false);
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
    ]
