module Parser.Check exposing (suite)

{-| The warnings the parser notes for the checker (`check` in `Worker.elm`).
Lines start at 0 with the first line of the section body.
-}

import Combine
import Expect
import Lia.Definition.Types exposing (Definition, default)
import Lia.Parser.Context as Context exposing (Context)
import Lia.Parser.Parser as Parser
import Lia.Section as Section
import Test exposing (Test, describe, test)


suite : Test
suite =
    describe "checker warnings"
        [ test "warnIf notes a problem at the start of the parser" <|
            \_ ->
                Combine.runParser (Context.warnIf (always True) "x" (Combine.string "ab")) ctx "ab"
                    |> Result.map (\( state, _, _ ) -> state.check.warnings)
                    |> Expect.equal (Ok [ { line = 0, column = 0, rule = "x" } ])
        , test "a warning of a failed alternative is dropped" <|
            \_ ->
                Combine.runParser
                    (Combine.or
                        (Context.warnIf (always True) "x" (Combine.string "a") |> Combine.ignore (Combine.string "X"))
                        (Combine.string "a")
                    )
                    ctx
                    "ab"
                    |> Result.map (\( state, _, _ ) -> state.check.warnings)
                    |> Expect.equal (Ok [])
        , test "correct LiaScript gives no warnings" <|
            \_ ->
                [ "[[X]] right"
                , "[[ ]] wrong"
                , ""
                , "[(X)] one"
                , "[( )] two"
                , ""
                , "{{1}}"
                , "shown"
                , ""
                , "--{{1}}--"
                , "spoken"
                , ""
                , "Text `[[X]]` and \\[[ and {1}{inline} and info@example.org"
                , ""
                , "```js"
                , "let a = [[1]]; let b = {{}}; @nomacro"
                , "```"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal []
        ]


ctx : Context
ctx =
    Context.init Nothing Nothing (default "" "")


warnings : Definition -> List String -> List ( Int, Int, String )
warnings definition lines =
    { indentation = 1, title = [], code = String.join "\n" lines ++ "\n" }
        |> Section.init 0 0
        |> Parser.parse_section identity definition
        |> Result.map (.warnings >> List.map (\w -> ( w.line, w.column, w.rule )))
        |> Result.withDefault []
