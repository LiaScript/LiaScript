port module Worker exposing (Flags, Model, Msg, main)

import Array
import Combine
import Dict
import Error.Report
import Http
import Json.Encode as JE
import Lia.Definition.Json.Encode as Def
import Lia.Definition.Parser
import Lia.Definition.Types
import Lia.Json.Encode as Lia
import Lia.Json.Meta as Meta
import Lia.Markdown.Quiz.Json as Quiz
import Lia.Markdown.Survey.Json as Survey
import Lia.Markdown.Task.Json as Task
import Lia.Parser.Context as Context
import Lia.Parser.Parser exposing (parse_definition)
import Lia.Script
import Lia.Update exposing (generate)
import Model exposing (State(..))
import Platform
import Process
import Task
import Url


port output : ( Bool, String ) -> Cmd msg


port input : (List String -> msg) -> Sub msg


port helper : ( String, String ) -> Cmd msg


type Msg
    = Handle (List String)
    | LiaParse
    | Load_ReadMe_Result String (Result Http.Error String)
    | Load_Template_Result String (Result Http.Error String)


{-| `source`, `templates`, `starts` and `next_start` are only used by the
checker (`check`): the course as given (without `\r`), the loaded templates,
the line of every section title in the source (reversed) and the line of the
next title while `parsing`.
-}
type alias Model =
    { state : State
    , cmd : String
    , code : Maybe String
    , source : String
    , templates : List { url : String, macros : List String, code : String }
    , starts : List Int
    , next_start : Int
    , lia : Lia.Script.Model
    }



-- MAIN


type alias Flags =
    { cmd : String }


main : Program Flags Model Msg
main =
    Platform.worker
        { init = init
        , update = update
        , subscriptions = \_ -> input Handle
        }


init : Flags -> ( Model, Cmd Msg )
init flags =
    ( Lia.Script.init
        { seed = 0
        , hasShareApi = Just False
        , openTOC = True
        , isFullscreen = False
        , settings = JE.null
        , backends = { support = [], enabled = False }
        , url = ""
        , readme = ""
        , origin = ""
        , anchor = Nothing
        }
        |> Model Idle "" Nothing "" [] [] 1
    , if flags.cmd == "" then
        Cmd.none

      else
        flags.cmd
            |> defines
            |> output
    )


defines : String -> ( Bool, String )
defines str =
    str
        |> parse_definition "" ""
        |> Result.map (Tuple.first >> Def.encode >> JE.encode 2 >> Tuple.pair True)
        |> Result.withDefault ( False, "" )


message : msg -> Cmd msg
message msg =
    Process.sleep 0
        |> Task.map (always <| msg)
        |> Task.perform identity


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Handle [ "defines", readme ] ->
            ( model
            , load_readme readme { model | cmd = "json" }
                |> Tuple.first
                |> parsing
                |> Tuple.first
                |> respond
                |> Tuple.second
            )

        Handle [ "template", url, data ] ->
            update (Load_Template_Result url (Ok data)) model

        Handle [ cmd, readme ] ->
            case Url.fromString readme of
                Nothing ->
                    load_readme readme { model | cmd = cmd }

                _ ->
                    let
                        lia =
                            Lia.Script.init
                                { seed = 0
                                , hasShareApi = Just False
                                , openTOC = True
                                , isFullscreen = False
                                , settings = JE.null
                                , backends = { support = [], enabled = False }
                                , url = ""
                                , readme = ""
                                , origin = ""
                                , anchor = Nothing
                                }
                    in
                    ( { model
                        | cmd = cmd
                        , lia =
                            { lia
                                | readme = readme
                            }
                      }
                    , download Load_ReadMe_Result readme
                    )

        Handle cmd ->
            ( model
            , cmd
                |> String.join ","
                |> error "Handle"
            )

        LiaParse ->
            parsing model

        Load_ReadMe_Result _ (Ok readme) ->
            load_readme readme model

        Load_ReadMe_Result url (Err info) ->
            ( { model | state = Error.Report.add model.state (parse_error info) }
            , info
                |> parse_error
                |> error (url ++ " Load_ReadMe_Result")
            )

        Load_Template_Result url (Ok template) ->
            parsing
                { model
                    | lia =
                        template
                            |> String.replace "\u{000D}" ""
                            |> Lia.Script.add_imports { model = model.lia, base = url }
                    , templates = { url = url, macros = macroNames template, code = template } :: model.templates
                    , state =
                        case model.state of
                            Parsing b templates ->
                                Parsing b (templates - 1)

                            _ ->
                                model.state
                }

        Load_Template_Result url (Err info) ->
            ( { model | state = Error.Report.add model.state (parse_error info) }
            , info
                |> parse_error
                |> error "Load_ReadMe_Result"
            )


error : String -> String -> Cmd Msg
error title =
    (++) ("Error (" ++ title ++ ") -> ") >> Tuple.pair False >> output


respond : Model -> ( Model, Cmd Msg )
respond model =
    ( { model | state = Idle }
    , case model.cmd of
        "json" ->
            model.lia
                |> Lia.encode
                |> JE.encode 2
                |> Tuple.pair True
                |> output

        "fulljson" ->
            fulljson False model

        "fulljson-meta" ->
            fulljson True model

        "check" ->
            check model

        _ ->
            error "unknown cmd" model.cmd
    )


{-| All syntax problems the parser noted, as JSON `problems` with the line in
the source file, a message and a hint what is expected. The `formulas` with
their line and the course `macros` are validated by the host with KaTeX, see
`src/entry/worker/index.js`. Lines count from 1, columns from 0.
-}
check : Model -> Cmd Msg
check model =
    let
        lines =
            Array.fromList (String.lines model.source)

        problem line column rule ( msg, hint ) =
            JE.object
                [ ( "line", JE.int line )
                , ( "column", JE.int column )
                , ( "rule", JE.string rule )
                , ( "message", JE.string msg )
                , ( "hint", JE.string hint )
                , ( "code", Array.get (line - 1) lines |> Maybe.withDefault "" |> JE.string )
                ]

        -- warnings count lines from 0 behind the title line `title`, -1 is the title itself, details may follow the rule name after a space
        warnings title =
            List.map
                (\w ->
                    case String.split " " w.rule of
                        rule :: details ->
                            problem (title + 1 + w.line) w.column rule (explain rule |> Tuple.mapFirst (\msg -> String.join " " (msg :: details)))

                        [] ->
                            problem (title + 1 + w.line) w.column w.rule (explain w.rule)
                )

        -- the main header is checked separately, `parse_definition` skips a broken one
        header =
            if String.startsWith "<!--" (String.trimLeft model.source) && not (String.startsWith "<!---" (String.trimLeft model.source)) then
                case Combine.runParser Lia.Definition.Parser.check (Context.init Nothing Nothing (Lia.Definition.Types.default "" "")) model.source of
                    Ok ( state, _, broken ) ->
                        warnings 0 (List.reverse state.check.warnings)
                            ++ (case broken of
                                    Just line ->
                                        [ problem (line + 1) 0 "header" (explain "header") ]

                                    Nothing ->
                                        []
                               )

                    Err _ ->
                        []

            else
                []

        lineOf str =
            lines
                |> Array.toIndexedList
                |> List.filter (Tuple.second >> String.contains str)
                |> List.head
                |> Maybe.map (Tuple.first >> (+) 1)

        -- shortcut: a macro counts as used if `@name`, `@'name` or `@[name]` is in the course or in another template, also within a code block
        isUsed code name =
            [ "@" ++ name, "@'" ++ name, "@[" ++ name ++ "]" ]
                |> List.any
                    (\call ->
                        String.indexes call code
                            |> List.any (\i -> not (String.any (\c -> Char.isAlphaNum c || c == '.' || c == '_' || c == '-') (String.slice (i + String.length call) (i + String.length call + 1) code)))
                    )

        unusedImports =
            model.templates
                |> List.reverse
                |> List.filter
                    (\t ->
                        let
                            code =
                                model.templates
                                    |> List.filter (.url >> (/=) t.url)
                                    |> List.map .code
                                    |> (::) model.source
                                    |> String.concat
                        in
                        t.macros /= [] && not (List.any (isUsed code) t.macros)
                    )
                |> List.map
                    (\{ url } ->
                        problem
                            (lineOf url |> Maybe.withDefault (lineOf "import:" |> Maybe.withDefault 1))
                            0
                            "unused-import"
                            (explain "unused-import" |> Tuple.mapFirst (\msg -> msg ++ " " ++ url))
                    )

        starts =
            model.starts |> List.reverse |> Array.fromList

        -- a formula is searched as written in the section body behind the previous one, one from a macro gets the title line
        locate title body { display, code } ( position, list ) =
            let
                delimiter =
                    if display then
                        "$$"

                    else
                        "$"

                needle =
                    delimiter ++ code ++ delimiter

                ( found, location ) =
                    case String.indexes needle (String.dropLeft position body) |> List.head of
                        Just i ->
                            let
                                before =
                                    String.left (position + i) body
                            in
                            ( position + i + String.length needle
                            , ( title + 1 + (String.indexes "\n" before |> List.length)
                              , String.length before - (String.indexes "\n" before |> List.reverse |> List.head |> Maybe.withDefault -1) - 1
                              )
                            )

                        Nothing ->
                            ( position, ( title, 0 ) )
            in
            ( found
            , JE.object
                [ ( "line", JE.int (Tuple.first location) )
                , ( "column", JE.int (Tuple.second location) )
                , ( "display", JE.bool display )
                , ( "formula", JE.string code )
                ]
                :: list
            )

        section i sec ( out, formulas ) =
            let
                title =
                    Array.get i starts |> Maybe.withDefault 1
            in
            ( out
                ++ warnings title sec.warnings
                ++ (case sec.error of
                        Just msg ->
                            [ problem title 0 "parse-error" ( msg, "" ) ]

                        Nothing ->
                            []
                   )
            , sec.formulas
                |> List.foldl (locate title sec.code) ( 0, formulas )
                |> Tuple.second
            )

        -- the last line of the file, a newline at its end opens no further line
        lastLine =
            if String.endsWith "\n" model.source then
                max 1 (Array.length lines - 1)

            else
                Array.length lines

        -- without a title there is no section, LiaScript shows nothing; the line behind the header
        noSection =
            if Array.isEmpty model.lia.sections && String.trim model.source /= "" then
                [ problem
                    (lineOf "-->" |> Maybe.map ((+) 1) |> Maybe.withDefault 1 |> min lastLine)
                    0
                    "parse-error"
                    ( model.lia.error |> Maybe.withDefault "The course has no section."
                    , "A course needs at least one title line starting with `#`, e.g. `# Title`. Everything before the first title is the header, as an HTML comment `<!-- ... -->`."
                    )
                ]

            else
                []

        ( problems, formulaList ) =
            (parseSection 0 model.lia).sections
                |> Array.toIndexedList
                |> List.foldl (\( i, sec ) -> section i sec) ( header ++ unusedImports ++ noSection, [] )
    in
    JE.object
        [ ( "problems", JE.list identity problems )
        , ( "formulas", formulaList |> List.reverse |> JE.list identity )
        , ( "macros", JE.dict identity JE.string model.lia.definition.formulas )
        ]
        |> JE.encode 2
        |> Tuple.pair True
        |> output


{-| The names of the macros a template defines, the keys `comment` and `icon`
are also stored as macros.
-}
macroNames : String -> List String
macroNames template =
    case parse_definition "" "" (String.replace "\u{000D}" "" template) of
        Ok ( definition, _ ) ->
            definition.macro
                |> Dict.keys
                |> List.filter (\name -> name /= "comment" && name /= "icon")

        Err _ ->
            []


{-| The number of newlines, used to count the lines of the source a section
takes.
-}
newlines : String -> Int
newlines =
    String.indexes "\n" >> List.length


{-| The course with the initial state of all quizzes, surveys and tasks, and
with `meta` their plain text description (see `Lia.Json.Meta`).
-}
fulljson : Bool -> Model -> Cmd Msg
fulljson withMeta model =
    let
        lia =
            parseSection 0 model.lia
    in
    ([ ( "lia"
       , Lia.encode lia
       )
     , ( "quiz"
       , lia.sections
            |> Array.map .quiz_vector
            |> JE.array Quiz.fromVector
       )
     , ( "survey"
       , lia.sections
            |> Array.map .survey_vector
            |> JE.array Survey.fromVector
       )
     , ( "task"
       , lia.sections
            |> Array.map .task_vector
            |> JE.array Task.fromVector
       )
     ]
        ++ (if withMeta then
                [ ( "meta", Meta.encode lia ) ]

            else
                []
           )
    )
        |> JE.object
        |> JE.encode 2
        |> Tuple.pair True
        |> output


explain : String -> ( String, String )
explain rule =
    case rule of
        "quiz" ->
            ( "`[[` or `[(` is shown as plain text, it is not a quiz or survey."
            , "Quiz options start their own line, without a list marker: `[[X]] right` and `[[ ]] wrong` (multiple choice), `[(X)] right` and `[( )] wrong` (single choice), `[[solution]]` (text input). All brackets must be closed."
            )

        "effect" ->
            ( "`{{` is shown as plain text, it is not an animation."
            , "Animations: `{{1}}` or `{{1-3}}` in its own line before the block. Narrator comments: `--{{1}}--` in its own line before the spoken text. Inline: `{1}{text}`."
            )

        "input-newline" ->
            ( "This quiz input `[[...]]` spans more than one line, a `]]` is missing in its first line."
            , "Close every input in the same line: `[[solution]]`, selections `[[(right)|wrong]]`, quiz options `[[X]] right`."
            )

        "macro" ->
            ( "This macro is not defined, it is shown as plain text."
            , "Define it in the header (`@name: ...` or a block `@name ... @end`), check the spelling, or import the template that defines it with `import: URL`. To show an @ as text, write `\\@`. If it is defined in the header, check the header: one line that is neither `key: value`, an indented continuation nor a block until `@end` makes the whole header be ignored."
            )

        "comment" ->
            ( "Free comments must be written as `<!--- ... --->`."
            , "`<!-- ... -->` is meant for attributes and styles directly in front of a block or behind an inline element (`<!-- style=\"color: red\" -->`), for the header and for hidden narrator comments `<!-- --{{1}}-- ... -->`. If it is meant for the next block, remove the blank line in between."
            )

        "empty-definition" ->
            ( "This definition has no value."
            , "`import:` needs one or more template URLs, a macro `@name:` needs its content in the same or in indented following lines, or as a block `@name` ... `@end`. Remove the line if it is not needed."
            )

        "header" ->
            ( "This line in the header is no definition, therefore the whole header is ignored."
            , "Every line in the header is `key: value`, an indented continuation of the previous value, a block `@name` ... `@end`, or ignored with `@@`. The header ends with `-->`."
            )

        "unused-import" ->
            ( "No macro of this imported template is used:"
            , "Remove the import, or use one of its macros. Ignore this, if the template is only imported for its scripts, styles or `@onload`."
            )

        "solution" ->
            ( "This `***` is not the start or end of a quiz solution, the solution is shown as normal text."
            , "The parts of a quiz follow each other without empty lines, in this order: the quiz, hints `[[?]] ...`, the checking `<script>`, the solution between two lines of `***`."
            )

        "hint" ->
            ( "This hint `[[?]]` does not belong to a quiz."
            , "Hints follow the quiz directly, before the checking `<script>` and the solution `***`."
            )

        "script" ->
            ( "This script is not the checking script of the quiz above, it is shown and executed as a normal script."
            , "The checking `<script>` follows the quiz or its hints directly, without an empty line, and stands before the solution `***`."
            )

        "linebreak" ->
            ( "The `\\` at the end of this line takes the newline, the empty line behind does not end the paragraph, the next block becomes part of it."
            , "Remove the `\\` at the end of the paragraph or add a second empty line. Only for a gap-text, whose input `[[...]]` follows, this is intended."
            )

        "html" ->
            ( "This HTML tag is shown as text, it could not be parsed."
            , "Close every tag in the right order (`<b><i>...</i></b>`), close the quotes of every attribute value, and check the spelling of the closing tag. A block element like `<div>` needs its closing tag `</div>`."
            )

        "table-cells" ->
            ( "This row has another number of cells than the first row of the table."
            , "Every row of a table, also the format row `|---|---|`, has the same number of cells as the header. Write an empty cell as `| |`, a `|` within a cell as `\\|`."
            )

        "table" ->
            ( "This looks like a table, but it is shown as text."
            , "A table row starts and ends with `|`: `| a | b |`. A header is followed by a format row like `|---|:---:|`, with as many cells as the header and only `-` and `:` in them."
            )

        "macro-params" ->
            ( "This macro call has more parameters than the macro uses."
            , "Parameters are separated by `,`. A parameter that contains `,` or `)` must be put in backticks: @name(`Hello, world`, second). Multi-line parameters go into triple backticks."
            )

        "macro-paren" ->
            ( "A `(` in this macro call is not closed, the call ends too early and the rest is shown as text."
            , "Close the parameter list with `)`. A parameter that contains `(`, `)` or `,` must be put in backticks: @name(`f(x, y)`)."
            )

        "code" ->
            ( "This code block is not closed, the rest is shown as text."
            , "A code block starts and ends with a line of three backticks: ```` ```js ```` ... ```` ``` ````. Use the same number of backticks to close it. Inline code within a line uses single backticks: `npm install`."
            )

        "formula" ->
            ( "`$` or `$$` is shown as text, the formula is not closed."
            , "Inline formulas are written as `$a^2$` within one line, block formulas as `$$ ... $$`. Close the formula with the same `$` or `$$`, a `$` as text is written as `\\$`."
            )

        "link" ->
            ( "`](` is shown as text, the link or image is broken."
            , "Links are written as `[text](url)`, images as `![alt](url)`, the text in `[...]` and the url must be in one line, do not break them. A `)` within the url is written as `%29`."
            )

        "quiz-mix" ->
            ( "Single choice `[( )]` and multiple choice `[[ ]]` options are mixed, they become two quizzes."
            , "A quiz uses only one kind of options: `[(X)]`/`[( )]` for single choice or `[[X]]`/`[[ ]]` for multiple choice."
            )

        "indentation" ->
            ( "This line is indented, but less than the list item above, it does not belong to the list anymore."
            , "Indent the content of a list item by the width of its marker: 2 spaces for `-`, `*` or `+`, 3 spaces for `1.`, use spaces instead of tabs."
            )

        "footnote" ->
            ( "There is no definition on this slide for the footnote:"
            , "Define the footnote on the same slide with `[^key]: text` at the beginning of a line, or inline as `[^key](text)`."
            )

        "comment-gap" ->
            ( "A narrator comment `--{{n}}--` has no text directly below it, an empty line or another block follows."
            , "Write the text of the comment directly in the line below `--{{n}}--`, without an empty line in between."
            )

        "effect-gap" ->
            ( "On this slide nothing is shown or read out at the animation steps:"
            , "Animations `{{n}}` and comments `--{{n}}--` count from 0 or 1 again on every slide and go on without gaps. Renumber them so that every step from 1 to the last one is used."
            )

        "problem" ->
            ( "This line could not be parsed as a block."
            , "Check for unclosed HTML tags, formulas or brackets in this line."
            )

        _ ->
            ( rule, "" )


parseSection : Int -> Lia.Script.Model -> Lia.Script.Model
parseSection active lia =
    if Array.length lia.sections == active then
        lia

    else
        parseSection
            (active + 1)
            (generate { lia | section_active = active })


parsing : Model -> ( Model, Cmd Msg )
parsing model =
    case model.state of
        Parsing False 0 ->
            respond model

        Parsing True templates_to_load ->
            case model.code of
                Nothing ->
                    parsing { model | state = Parsing False templates_to_load }

                Just code ->
                    let
                        ( lia, remaining_code ) =
                            Lia.Script.parse_section model.lia code

                        -- for the checker: the section took the lines of `code` up to the remaining code
                        consumed =
                            newlines code - newlines (Maybe.withDefault "" remaining_code)

                        new_model =
                            { model
                                | lia = lia
                                , code = remaining_code
                                , starts = model.next_start :: model.starts
                                , next_start = model.next_start + consumed
                            }
                    in
                    -- no view to update, so no need to yield
                    parsing new_model

        _ ->
            ( model, Cmd.none )


load_readme : String -> Model -> ( Model, Cmd Msg )
load_readme readme model =
    let
        source =
            String.replace "\u{000D}" "" readme

        initial =
            Lia.Script.init_script model.lia source
    in
    load
        { model
            | source = source
            , starts = []

            -- `parse_definition` appends a newline and returns the code from the first title `#` on
            , next_start =
                case initial.code of
                    Just code ->
                        newlines source + 1 - newlines code + 1

                    Nothing ->
                        1
        }
        initial.model
        initial.code
        initial.templates


debug : String -> String -> Cmd msg
debug title msg =
    helper ( "debug", title ++ " " ++ msg )


load : Model -> Lia.Script.Model -> Maybe String -> List String -> ( Model, Cmd Msg )
load model lia code templates =
    case ( code, templates ) of
        ( Just code_, [] ) ->
            ( { model
                | lia = lia
                , state = Parsing True 0
                , code = Just code_
              }
            , message LiaParse
            )

        ( Just code_, templates_ ) ->
            ( { model
                | lia = lia
                , state = Parsing True <| List.length templates_
                , code = Just code_
              }
            , templates
                |> List.map
                    (\url ->
                        -- the checker runs in node without XMLHttpRequest, its host loads all templates
                        if String.startsWith "http" url && model.cmd /= "check" then
                            download Load_Template_Result url

                        else
                            helper ( "file", url )
                    )
                |> (::) (message LiaParse)
                |> Cmd.batch
            )

        ( Nothing, _ ) ->
            let
                new_model =
                    { model
                        | lia = lia
                        , state =
                            lia.error
                                |> Maybe.withDefault ""
                                |> Error.Report.add model.state
                    }
            in
            ( new_model
            , -- the checker always answers, also for a course without a title
              if model.cmd == "check" then
                check new_model

              else
                Cmd.none
            )


parse_error : Http.Error -> String
parse_error msg =
    case msg of
        Http.BadUrl url ->
            "Bad Url " ++ url

        Http.Timeout ->
            "Network timeout"

        Http.BadStatus int ->
            "Bad status " ++ String.fromInt int

        Http.NetworkError ->
            "Network error"

        Http.BadBody body ->
            "Bad body " ++ body


{-| **@private:** Used by multiple times to connect a download with a message.
-}
download : (String -> Result Http.Error String -> Msg) -> String -> Cmd Msg
download msg url =
    Http.get
        { url = url
        , expect = Http.expectString (msg url)
        }
