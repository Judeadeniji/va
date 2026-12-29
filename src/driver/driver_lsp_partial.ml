open Va_base
open Driver_lsp_binding_tys

(* Suppress every type whose proof depended on a neutralized
   region. Direct dependence: the binding sits inside a region, or
   the expression its type came from touches one, or a return type
   was inferred from a body containing one. Transitive dependence:
   a defining expression that mentions a suppressed name, iterated
   to a fixpoint, since [const b = a + 1] is only as known as [a].
   Mention is a word-boundary text search in the defining span;
   shadowing can only over-suppress, never invent. *)
let suppress_dependent text regions annotated_fns bindings pattern_tys
    fn_returns closure_returns arg_hints =
  match regions with
  | [] ->
      ( bindings,
        List.map (fun (span, rendered, _) -> (span, rendered)) pattern_tys,
        List.map
          (fun (name, span, rendered, _) -> (name, span, rendered))
          fn_returns,
        List.map
          (fun (span, rendered) -> (span.Span.start_off, rendered))
          closure_returns,
        arg_hints )
  | _ ->
      let intersects a b =
        a.Span.start_off < b.Span.end_off && b.Span.start_off < a.Span.end_off
      in
      let within inner outer =
        outer.Span.start_off <= inner.Span.start_off
        && inner.Span.end_off <= outer.Span.end_off
      in
      let touches span = List.exists (intersects span) regions in
      let inside span = List.exists (within span) regions in
      (* Words in a defining span, computed once per span: the
         fixpoint below asks about every tainted name, and rescanning
         the text for each one is quadratic on a large file. A span
         outside this text belongs to a dependency or an instantiated
         generic body and mentions nothing here. *)
      let words_of span =
        let n = String.length text in
        if span.Span.start_off < 0 || span.Span.end_off > n then []
        else
          let slice =
            String.sub text span.Span.start_off
              (span.Span.end_off - span.Span.start_off)
          in
          let words = ref [] in
          let i = ref 0 in
          while !i < String.length slice do
            if Driver_lsp_pos.is_word_char slice.[!i] then (
              let j = ref !i in
              while
                !j < String.length slice
                && Driver_lsp_pos.is_word_char slice.[!j]
              do
                incr j
              done;
              words := String.sub slice !i (!j - !i) :: !words;
              i := !j)
            else incr i
          done;
          List.sort_uniq String.compare !words
      in
      let binding_words =
        List.map
          (fun binding ->
            ( binding,
              match binding.bdep with Some dep -> words_of dep | None -> [] ))
          bindings
      in
      let fn_words =
        List.map
          (fun ((_, _, _, body) as fn) ->
            (fn, match body with Some body -> words_of body | None -> []))
          fn_returns
      in
      let dep_mentions dep tainted =
        match dep with
        | None -> false
        | Some span ->
            let words = words_of span in
            List.exists (fun name -> List.mem name words) tainted
      in
      let binding_doomed tainted (binding, words) =
        inside binding.bspan
        || (match binding.bdep with Some dep -> touches dep | None -> false)
        || List.exists (fun name -> List.mem name words) tainted
      in
      (* A written return type does not depend on the body, so a
         broken body neither hides it nor taints its callers. *)
      let fn_doomed tainted ((name, span, _, _), words) =
        (not (List.mem (name, span.Span.start_off) annotated_fns))
        && (touches span
           || List.exists (fun name -> List.mem name words) tainted)
      in
      (* Names doomed before any mention check: bindings a region
         touched directly, and functions whose body contains one,
         since their inferred return type may have changed. *)
      let tainted =
        List.filter_map
          (fun ((binding, _) as entry) ->
            if binding_doomed [] entry then Some binding.bname else None)
          binding_words
        @ List.filter_map
            (fun (((name, _, _, _), _) as entry) ->
              if fn_doomed [] entry then Some name else None)
            fn_words
      in
      let rec fixpoint tainted =
        let grown =
          List.filter_map
            (fun ((binding, _) as entry) ->
              if
                binding_doomed tainted entry
                && not (List.mem binding.bname tainted)
              then Some binding.bname
              else None)
            binding_words
          @ List.filter_map
              (fun (((name, _, _, _), _) as entry) ->
                if fn_doomed tainted entry && not (List.mem name tainted) then
                  Some name
                else None)
              fn_words
        in
        match grown with [] -> tainted | _ -> fixpoint (grown @ tainted)
      in
      let tainted = fixpoint tainted in
      ( binding_words
        |> List.filter (fun entry -> not (binding_doomed tainted entry))
        |> List.map fst,
        pattern_tys
        |> List.filter (fun (span, _, dep) ->
            (not (inside span))
            && (match dep with Some dep -> not (touches dep) | None -> true)
            && not (dep_mentions dep tainted))
        |> List.map (fun (span, rendered, _) -> (span, rendered)),
        fn_words
        |> List.filter (fun entry -> not (fn_doomed tainted entry))
        |> List.map (fun ((name, span, rendered, _), _) ->
            (name, span, rendered)),
        closure_returns
        |> List.filter (fun (span, _) ->
            (not (touches span))
            && not
                 (List.exists
                    (fun name -> List.mem name (words_of span))
                    tainted))
        |> List.map (fun (span, rendered) -> (span.Span.start_off, rendered)),
        List.filter
          (fun (offset, end_off, _) ->
            not
              (List.exists
                 (fun region ->
                   region.Span.start_off <= offset
                   && end_off <= region.Span.end_off)
                 regions))
          arg_hints )
