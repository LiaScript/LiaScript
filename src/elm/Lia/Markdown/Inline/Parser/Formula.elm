module Lia.Markdown.Inline.Parser.Formula exposing (formula)

import Combine exposing (Parser, ignore, keep, modifyState, onsuccess, or, regex, string)
import Lia.Markdown.HTML.Attributes exposing (Parameters)
import Lia.Markdown.Inline.Types exposing (Inline(..))
import Lia.Parser.Context exposing (Context)
import Lia.Parser.Helper exposing (stringTill)


formula : Parser Context (Parameters -> Inline)
formula =
    or formula_block formula_inline


formula_inline : Parser Context (Parameters -> Inline)
formula_inline =
    string "$"
        |> keep (regex "[^\n$]+")
        |> ignore (string "$")
        |> store False


formula_block : Parser Context (Parameters -> Inline)
formula_block =
    string "$$"
        |> keep (stringTill (string "$$"))
        |> store True


{-| The formula is also noted for the checker, which validates it with KaTeX.
-}
store : Bool -> Parser Context String -> Parser Context (Parameters -> Inline)
store display =
    Combine.andThen
        (\code ->
            modifyState
                (\s ->
                    let
                        check =
                            s.check
                    in
                    { s | check = { check | formulas = { display = display, code = code } :: check.formulas } }
                )
                |> onsuccess
                    (Formula
                        (if display then
                            "true"

                         else
                            "false"
                        )
                        code
                    )
        )
