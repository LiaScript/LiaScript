module Parser.Check exposing (suite)

{-| The warnings the parser notes for the checker (`check` in `Worker.elm`).
Lines start at 0 with the first line of the section body.
-}

import Combine
import Expect
import Lia.Definition.Parser as Definition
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
        , test "broken quizzes, effects and macros are found at their position" <|
            \_ ->
                [ "Text [[X] right"
                , "a [( b"
                , "{{1}"
                , "--{{2}--"
                , "@undefinedMacro(1,2)"
                , ""
                , "| a | b |"
                , "|---|---|"
                , "| [[X] | 1 |"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal
                        [ ( 0, 5, "quiz" )
                        , ( 1, 2, "quiz" )
                        , ( 2, 0, "effect" )
                        , ( 3, 2, "effect" )
                        , ( 4, 0, "macro" )
                        , ( 8, 2, "quiz" )
                        ]
        , test "HTML that could not be parsed" <|
            \_ ->
                [ "<div>"
                , "text"
                , ""
                , "a <b>bold <i>both</b> italic</i>"
                , "a <span style=\"color:red>red</span>"
                , "a <b and c> and <br> and <i>ok</i>"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal
                        [ ( 0, 0, "html" )
                        , ( 3, 2, "html" )
                        , ( 3, 17, "html" )
                        , ( 4, 2, "html" )
                        , ( 4, 28, "html" )
                        ]
        , test "an input that runs into the next line" <|
            \_ ->
                [ "- [[X] right"
                , "- [[ ]] wrong"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 0, 2, "input-newline" ) ]
        , test "a single $ is only a problem if LaTeX follows" <|
            \_ ->
                [ "costs 5 $"
                , "a $\\frac{1}{2} b"
                , "a $x_{1} b"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 1, 2, "formula" ), ( 2, 2, "formula" ) ]
        , test "a line break with an empty line behind joins the next block" <|
            \_ ->
                [ "text \\"
                , ""
                , "next block"
                , ""
                , "gap-text \\"
                , ""
                , "[[ 96 ]]"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 0, 5, "linebreak" ) ]
        , test "broken tables" <|
            \_ ->
                [ "| a | b |"
                , "|---|---|"
                , "| 1 | 2 | 3 |"
                , "| 1 \\| 2 | |"
                , ""
                , "| a | b |"
                , "|-x-|---|"
                , ""
                , "a | b"
                , "--|--"
                , ""
                , "| a | b |"
                , "|---|---|"
                , "| 1 | 2"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal
                        [ ( 2, 0, "table-cells" )
                        , ( 6, 0, "table" )
                        , ( 9, 0, "table" )
                        , ( 13, 0, "table" )
                        ]
        , test "unclosed code, formula, link and mixed quizzes" <|
            \_ ->
                [ "a $$b"
                , ""
                , "[link](http://x.org and ![image](i.png"
                , ""
                , "[[X]] a"
                , "[( )] b"
                , ""
                , "[(X)] c"
                , ""
                , "[[X]] d"
                , ""
                , "```js"
                , "let a = 1"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal
                        [ ( 0, 2, "formula" )
                        , ( 2, 5, "link" )
                        , ( 2, 31, "link" )
                        , ( 5, 0, "quiz-mix" )
                        , ( 11, 0, "code" )
                        ]
        , test "free comments, only <!--- ---> is allowed" <|
            \_ ->
                [ "<!-- free -->"
                , ""
                , "<!--- allowed --->"
                , ""
                , "<!-- style=\"color: red\" -->"
                , "styled"
                , ""
                , "<!-- class=\"lost\" -->"
                , ""
                , "not styled"
                , ""
                , "<!-- --{{1}}-- hidden narrator -->"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 0, 0, "comment" ), ( 7, 0, "comment" ) ]
        , test "quiz parts in the right order give no warnings" <|
            \_ ->
                [ "[[ok]]"
                , "[[?]] hint"
                , "<script>true</script>"
                , "***"
                , "solution"
                , "***"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal []
        , test "detached solution, hint and script" <|
            \_ ->
                [ "[[ok]]"
                , ""
                , "***"
                , "solution"
                , "***"
                , ""
                , "[[ok]]"
                , "***"
                , "solution"
                , "***"
                , "[[?]] hint"
                , ""
                , "[[ok]]"
                , ""
                , "<script>true</script>"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal
                        [ ( 2, 0, "solution" )
                        , ( 4, 0, "solution" )
                        , ( 10, 0, "hint" )
                        , ( 14, 0, "script" )
                        ]
        , test "a line indented less than its list item falls out of the list" <|
            \_ ->
                [ "1. three spaces needed"
                , "  two given"
                , ""
                , "- a"
                , ""
                , "  right"
                , "  - nested"
                , "   one short"
                , ""
                , "1. a"
                , "\ttab"
                , ""
                , "no indentation is a new paragraph"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 1, 0, "indentation" ), ( 7, 2, "indentation" ), ( 10, 0, "indentation" ) ]
        , test "the indentation within quotes" <|
            \_ ->
                [ ">1. a"
                , ">  falls out"
                , ""
                , "> 1. a"
                , ">"
                , ">    stays"
                , ""
                , "> - a"
                , ">"
                , "> - b"
                , "> after the list"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 1, 2, "indentation" ) ]
        , test "a task list followed by a list item stays within its list" <|
            \_ ->
                [ "1. a"
                , ""
                , "   - [ ] x"
                , "   - y"
                , ""
                , "   P"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal []
        , test "a line with only spaces is no problem" <|
            \_ ->
                [ "---", " ", "text" ]
                    |> warnings (default "" "")
                    |> Expect.equal []
        , test "macro parameters" <|
            \_ ->
                case Parser.parse_definition "" "" "<!--\n@one: [@0]\n@inner: @one(@0)\n-->\n# T\n" of
                    Ok ( definition, _ ) ->
                        [ "@one(`a, b`) and @one(a)"
                        , "@one(Hello, World)"
                        , "@one(f(x), y)"
                        , "@inner(a, b)"
                        ]
                            |> warnings definition
                            |> Expect.equal
                                [ ( 1, 0, "macro-params" )
                                , ( 2, 0, "macro-paren" )
                                , ( 3, 0, "macro-params" )
                                ]

                    Err msg ->
                        Expect.fail msg
        , test "lines added by a macro expansion are not counted" <|
            \_ ->
                case Parser.parse_definition "" "" "<!--\n@two\none\n\ntwo\n@end\n-->\n# T\n" of
                    Ok ( definition, _ ) ->
                        [ "@two"
                        , ""
                        , "a [( b"
                        ]
                            |> warnings definition
                            |> Expect.equal [ ( 2, 2, "quiz" ) ]

                    Err msg ->
                        Expect.fail msg
        , test "a warning within a macro expansion gets the line of the call" <|
            \_ ->
                case Parser.parse_definition "" "" "<!--\n@broken\none\n\n[[X] two\n@end\n-->\n# T\n" of
                    Ok ( definition, _ ) ->
                        [ "text"
                        , ""
                        , "ab @broken"
                        , ""
                        , "a [( b"
                        ]
                            |> warnings definition
                            |> Expect.equal [ ( 2, 3, "quiz" ), ( 4, 2, "quiz" ) ]

                    Err msg ->
                        Expect.fail msg
        , test "a warning in a nested expansion gets the line of the outer call" <|
            \_ ->
                case Parser.parse_definition "" "" "<!--\n@inner\none\n\n[[X] two\n@end\n@outer\nx\n\n@inner\n@end\n-->\n# T\n" of
                    Ok ( definition, _ ) ->
                        [ "text", "", "@outer", "", "a [( b" ]
                            |> warnings definition
                            |> Expect.equal [ ( 2, 0, "quiz" ), ( 4, 2, "quiz" ) ]

                    Err msg ->
                        Expect.fail msg
        , test "text behind an expansion keeps the column of the source line" <|
            \_ ->
                case Parser.parse_definition "" "" "<!--\n@long: Hello World!!\n@two\none\n\ntwo\n@end\n-->\n# T\n" of
                    Ok ( definition, _ ) ->
                        [ "Some @long text [( x"
                        , ""
                        , "Some @two text [( x"
                        , "y [( z"
                        ]
                            |> warnings definition
                            |> Expect.equal [ ( 0, 16, "quiz" ), ( 2, 15, "quiz" ), ( 3, 2, "quiz" ) ]

                    Err msg ->
                        Expect.fail msg
        , test "a warning within a macro listing is reported at the line of the listing" <|
            \_ ->
                case Parser.parse_definition "" "" "<!--\n@bad: @0 [( x\n-->\n# T\n" of
                    Ok ( definition, _ ) ->
                        [ "text"
                        , ""
                        , "```js @bad"
                        , "code"
                        , "```"
                        ]
                            |> warnings definition
                            |> Expect.equal [ ( 2, 0, "quiz" ) ]

                    Err msg ->
                        Expect.fail msg
        , test "an expansion within a parameter does not shift the lines behind it" <|
            \_ ->
                case Parser.parse_definition "" "" "<!--\n@wrap: [@0]\n@two\none\n\ntwo\n@end\n-->\n# T\n" of
                    Ok ( definition, _ ) ->
                        [ "@wrap(@two)"
                        , ""
                        , "a [( b"
                        ]
                            |> warnings definition
                            |> Expect.equal [ ( 2, 2, "quiz" ) ]

                    Err msg ->
                        Expect.fail msg
        , test "a problem within an ascii-art string is reported at the drawing" <|
            \_ ->
                [ "text"
                , ""
                , "```ascii"
                , "\"[[X] q\""
                , "```"
                , ""
                , "a [( b"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 2, 0, "quiz" ), ( 6, 2, "quiz" ) ]
        , test "a problem within an svg foreignObject is reported at the svg" <|
            \_ ->
                [ "text"
                , ""
                , "<svg width=\"10\" height=\"10\"><foreignObject>[[X] q</foreignObject></svg>"
                , ""
                , "a [( b"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 2, 0, "quiz" ), ( 4, 2, "quiz" ) ]
        , test "a narrator comment needs its text in the next line" <|
            \_ ->
                [ "--{{0}}--"
                , ""
                , "text"
                , ""
                , "--{{1}}--"
                , "text"
                , ""
                , "--{{2}}--"
                , ""
                , "{{2}}"
                , "shown"
                ]
                    |> warnings (default "" "")
                    |> List.filter (\( _, _, rule ) -> rule == "comment-gap")
                    |> Expect.equal [ ( 0, 9, "comment-gap" ), ( 7, 0, "comment-gap" ) ]
        , test "animation steps without gaps" <|
            \_ ->
                [ "{{0}}"
                , "a"
                , ""
                , "--{{1}}--"
                , "b"
                , ""
                , "{{2-3}} c and {4}{d}"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal []
        , test "animation steps that are not used" <|
            \_ ->
                [ "--{{5}}--"
                , "a"
                , ""
                , "{{5}}"
                , "b"
                , ""
                , "{{7}}"
                , "c"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( -1, 0, "effect-gap 1, 2, 3, 4, 6" ) ]
        , test "footnotes without a definition on the slide" <|
            \_ ->
                [ "Text[^1] and [^2] and [^3](inline)"
                , ""
                , "[^1]: defined"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 0, 13, "footnote 2" ) ]
        , test "definitions without a value" <|
            \_ ->
                [ "<!--"
                , "import:"
                , "@empty:"
                , "@full: content"
                , "-->"
                , "text"
                ]
                    |> warnings (default "" "")
                    |> Expect.equal [ ( 1, 0, "empty-definition" ), ( 2, 0, "empty-definition" ) ]
        , test "the line where a header stops being a header" <|
            \_ ->
                "<!--\nauthor: X\n\n@one: a\nno definition\n-->\n# T\n"
                    |> Combine.runParser Definition.check (Context.init Nothing Nothing (default "" ""))
                    |> Result.map (\( _, _, line ) -> line)
                    |> Expect.equal (Ok (Just 4))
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
