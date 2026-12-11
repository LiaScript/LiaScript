module Lia.Utils exposing
    ( array_getLast
    , array_setLast
    , btn
    , btnIcon
    , checkFalse
    , checkPersistency
    , combobox
    , deactivate
    , dropdownList
    , focus
    , formatDate
    , get
    , icon
    , identicon
    , labeledOption
    , modal
    , newTab
    , newTabHint
    , noTranslate
    , onEnter
    , onKeyDown
    , percentage
    , scheduleFocus
    , shuffle
    , string2Color
    , string2ColorRange
    , toEscapeString
    , urlBasePath
    , urlDecodeIfEncoded
    , urlQuery
    , viewIdenticon
    )

import Accessibility.Aria as A11y_Aria
import Accessibility.Key as A11y_Key
import Accessibility.Role as A11y_Role
import Array exposing (Array)
import Browser.Dom as Dom
import Dict exposing (Dict)
import Html exposing (Attribute, Html)
import Html.Attributes as Attr
import Html.Events as Event
import I18n.Translations exposing (Lang, baseCloseDialog, baseNewTab)
import Json.Decode as JD
import List.Extra
import Process
import Task
import Time
import Url


{-| Convert common JavaScript string escapes elm escapes:

    toEscapeString "javascript \" \n" == "javascript \\\" \\n"

-}
toEscapeString : String -> String
toEscapeString str =
    str
        |> String.replace "\\" "\\\\"
        |> String.replace "\"" "\\\""
        |> String.replace "'" "\\'"
        |> String.replace "`" "\\`"
        |> String.replace "\n" "\\n"
        |> String.replace "\t" "\\t"
        |> String.replace "${" "\\${"


{-| Pass the key code of every key down and stop its propagation.
-}
onKeyDown : (Int -> msg) -> Html.Attribute msg
onKeyDown tagger =
    Event.stopPropagationOn "keydown"
        (JD.map (\x -> ( x, True )) (JD.map tagger Event.keyCode))


{-| Get the ith element of a list, a negative index returns the first one:

    get 2 [ 1, 2, 3, 4, 5 ] == Just 3

-}
get : Int -> List x -> Maybe x
get i =
    List.drop i >> List.head


{-| Release a message if the user releases the Enter key.
-}
onEnter : msg -> Html.Attribute msg
onEnter msg =
    Event.keyCode
        |> JD.andThen
            (\code ->
                if code == 13 then
                    JD.succeed msg

                else
                    JD.fail "not ENTER"
            )
        |> Event.on "keyup"


{-| Render a transparent button with an icon that complies with a11y standards.
-}
btnIcon :
    { title : String
    , tabbable : Bool
    , msg : Maybe msg
    , icon : String
    }
    -> List (Html.Attribute msg)
    -> Html msg
btnIcon config attr =
    btn config
        attr
        [ icon config.icon
            [ Attr.class "lia-btn__icon" ]
        ]


{-| Render a button that must at least have a title, an onClick event and be tabbable.
If there is no message defined, then the key is disabled.
-}
btn :
    { config
        | title : String
        , tabbable : Bool
        , msg : Maybe msg
    }
    -> List (Attribute msg)
    -> List (Html msg)
    -> Html msg
btn { title, tabbable, msg } =
    List.append
        (Attr.class "lia-btn"
            :: (case msg of
                    Just onClick ->
                        [ Event.onClick onClick ]

                    Nothing ->
                        -- not `disabled`, which would drop the focus, if it
                        -- was the focused button that got deactivated
                        [ A11y_Aria.disabled True
                        , Attr.class "lia-btn--disabled is-disabled"
                        ]
               )
            ++ [ A11y_Key.tabbable tabbable
               , A11y_Aria.hidden (not tabbable)
               , if String.isEmpty title then
                    Attr.class ""

                 else
                    Attr.title title
               ]
        )
        >> Html.button


{-| To be used for button icons ...
-}
icon : String -> List (Attribute msg) -> Html msg
icon class attributes =
    Html.i
        (List.append
            [ A11y_Aria.hidden True
            , Attr.class "icon"
            , Attr.class class
            ]
            attributes
        )
        []


{-| Move the focus to the element with the given id.
-}
focus : msg -> String -> Cmd msg
focus msg =
    Dom.focus >> Task.attempt (always msg)


{-| Move the focus after a delay in milliseconds (default 500).
-}
scheduleFocus : Maybe Float -> msg -> String -> Cmd msg
scheduleFocus delay msg elementID =
    Process.sleep (Maybe.withDefault 500 delay)
        |> Task.andThen (always (Dom.focus elementID))
        |> Task.attempt (always msg)


{-| Create custom modals, which overlay the entire view.
-}
modal : Lang -> Bool -> msg -> Maybe (List (Html msg)) -> List (Html msg) -> Html msg
modal lang activeBorder msgClose controls content =
    -- the custom element moves the focus in and out, see webcomponents/modal.ts
    Html.node "lia-modal"
        [ Attr.class "lia-modal"
        , A11y_Aria.modal True
        , A11y_Role.dialog
        , A11y_Key.onKeyDown [ A11y_Key.escape msgClose ]
        ]
        [ Html.div [ Attr.class "lia-modal__inner" ]
            [ Html.div [ Attr.class "lia-modal__close" ]
                [ btnIcon
                    { icon = "icon-close"
                    , msg = Just msgClose
                    , tabbable = True
                    , title = baseCloseDialog lang
                    }
                    [ Attr.class "lia-btn--transparent"
                    , Attr.id "lia-modal__close"
                    ]
                ]
            , content
                |> Html.div [ Attr.class "lia-modal__content" ]
            , controls
                |> Maybe.map (Html.div [ Attr.class "lia-modal__controls" ])
                |> Maybe.withDefault (Html.text "")
            ]
        , Html.div
            [ Attr.class "lia-modal__outer"
            , if activeBorder then
                Event.onClick msgClose

              else
                Attr.class ""
            ]
            []
        ]


{-| Deactivate tabs and aria within an attribute list entirely, used for deactivating in modals.
-}
deactivate : Bool -> List (Attribute msg) -> List (Attribute msg)
deactivate true attr =
    if true then
        A11y_Aria.hidden True :: Attr.attribute "inert" "" :: attr

    else
        attr


{-| -}
array_getLast : Array a -> Maybe a
array_getLast array =
    Array.get (Array.length array - 1) array


{-| -}
array_setLast : a -> Array a -> Array a
array_setLast a array =
    Array.set (Array.length array - 1) a array


{-| Add indications for google-translate and others to not translate this element.
-}
noTranslate : List (Attribute msg) -> List (Attribute msg)
noTranslate =
    List.append [ Attr.attribute "class" "notranslate", Attr.attribute "translate" "no" ]


{-| This is a generic helper function for generating pseudorandom colors from
strings. The first value defines some kind of upper-bound. The lower it is, the
darker the resulting color will be. Use 255 as max to get all colors from black
to white.

    string2Color 255 "red" == "rgb(5,200,112)"

    string2Color 255 "RED" == "rgb(228,168,80)"

    string2Color 111 "RED" == "rgb(93,57,80)"

-}
string2Color : Int -> String -> String
string2Color =
    string2ColorRange 0


{-| The same as `string2Color`, but every channel is shifted by offset.
-}
string2ColorRange : Int -> Int -> String -> String
string2ColorRange offset maxValue url =
    url
        |> String.toList
        -- the character codes are summed up alternately in r, g, and b
        |> List.indexedMap (\i char -> ( modBy 3 i, Char.toCode char ))
        |> List.foldl
            (\( channel, code ) ( r, g, b ) ->
                case channel of
                    0 ->
                        ( r + code, g, b )

                    1 ->
                        ( r, g + code, b )

                    _ ->
                        ( r, g, b + code )
            )
            ( 11111, 99, 12 )
        |> (\( r, g, b ) ->
                "rgb("
                    ++ (String.fromInt <| offset + modBy maxValue r)
                    ++ ","
                    ++ (String.fromInt <| offset + modBy maxValue g)
                    ++ ","
                    ++ (String.fromInt <| offset + modBy maxValue b)
                    ++ ")"
           )


{-| A curated set of neutral, inoffensive emoji (animals, plants, food,
everyday objects) used by `identicon`. Deliberately excludes anything that
could read as rude, violent, or otherwise inappropriate for a classroom.
-}
identiconSymbols : Array String
identiconSymbols =
    Array.fromList
        [ "🐶"
        , "🐱"
        , "🦊"
        , "🦁"
        , "🐯"
        , "🐼"
        , "🐨"
        , "🐰"
        , "🐧"
        , "🐦"
        , "🦅"
        , "🦄"
        , "🐬"
        , "🐳"
        , "🦋"
        , "🐞"
        , "🐝"
        , "🐢"
        , "🦔"
        , "🦒"
        , "🦖"
        , "🦕"
        , "🌹"
        , "🌻"
        , "🌵"
        , "🍀"
        , "☀️"
        , "🌙"
        , "⭐"
        , "🪐"
        , "❄️"
        , "🌊"
        , "🍎"
        , "🍓"
        , "⚽"
        , "🏀"
        , "🏈"
        , "🏓"
        , "🛹"
        , "🎿"
        , "🏆"
        , "🥇"
        , "🎵"
        , "🎸"
        , "🎹"
        , "🎧"
        , "🎤"
        , "🎨"
        , "📷"
        , "🎮"
        , "🎁"
        , "🎈"
        , "🎉"
        , "🎯"
        , "🧸"
        , "🏎️"
        , "🚲"
        , "✈️"
        , "⛵"
        , "💻"
        , "📱"
        , "⌚"
        , "💡"
        , "🔭"
        , "🔬"
        , "📚"
        , "✏️"
        , "🎒"
        , "💎"
        , "👑"
        , "🕶️"
        , "👟"
        , "🎓"
        , "🔑"
        ]


{-| Keep in sync with `identicon` in src/typescript/helper.ts, which gives
templates the same color and emoji (LIA.classroom.layer).

A small, deterministic per-user "avatar" derived only from a string
(typically a peer id): a `string2Color` background plus a symbol picked from
`identiconSymbols`. The same id always yields the same result on every
client, with no coordination needed -- useful to visually tell two users
with the same display name apart.

-}
identicon : String -> { color : String, symbol : String }
identicon id =
    { color = string2Color 180 id
    , symbol =
        id
            |> String.foldl (\c acc -> acc + Char.toCode c) 0
            |> modBy (Array.length identiconSymbols)
            |> (\i -> Array.get i identiconSymbols)
            |> Maybe.withDefault "❔"
    }


{-| Render the `identicon` for a given id as "<emoji> <colored diamond>".
Emoji glyphs are drawn by the platform's color emoji font and ignore CSS
`color`, so only the diamond actually carries the `string2Color` hue -- the
emoji contributes shape, the diamond contributes color. Marked
`aria-hidden`, since it is a purely visual disambiguation aid -- the
adjacent name text already carries the accessible label.
-}
viewIdenticon : String -> Html msg
viewIdenticon id =
    let
        { color, symbol } =
            identicon id
    in
    Html.span
        [ Attr.attribute "aria-hidden" "true" ]
        [ Html.span [ Attr.style "color" color ] [ Html.text " ◆" ]
        , Html.text symbol
        ]


{-| Return rounded percentage up to two digits.

    percentage 3.14159 1 == 31.83

-}
percentage : Float -> Int -> Float
percentage total i =
    toFloat (round ((10000.0 * toFloat i) / total)) / 100.0


{-| Is a macro value not switched off? `0`, `false`, `off` and `disable` (or
words starting with them, ignoring the case) switch it off.
-}
checkFalse : String -> Bool
checkFalse string =
    let
        value =
            string |> String.trim |> String.toLower
    in
    not (value == "0" || List.any (\prefix -> String.startsWith prefix value) [ "false", "off", "disable" ])


{-| Will check any dict for the persistent macro.
-}
checkPersistency : Dict String String -> Bool
checkPersistency =
    Dict.get "persistent"
        >> Maybe.map checkFalse
        >> Maybe.withDefault False


{-| Cut of the file from an URL-string and return only the base:

    urlBasePath "http://xy.com/path/file.me" == Just "http://xy.com/path/"

    urlBasePath somefileonly.md == Nothing

-}
urlBasePath : String -> Maybe String
urlBasePath =
    String.split "/"
        >> List.Extra.unconsLast
        >> Maybe.map
            (Tuple.second
                >> String.join "/"
                >> (\path -> path ++ "/")
            )


{-| The part after the last `?`, if there is one.
-}
urlQuery : String -> Maybe String
urlQuery =
    String.split "?"
        >> List.tail
        >> Maybe.andThen List.Extra.last


{-| Reorder the rows by sorting them along a random order (rows without an
order are dropped).
-}
shuffle : Maybe (List Int) -> List x -> List x
shuffle randomize rows =
    case randomize of
        Nothing ->
            rows

        Just order ->
            rows
                |> List.map2 Tuple.pair order
                |> List.sortBy Tuple.first
                |> List.map Tuple.second


{-| A course URL as it is passed in the query: percent decoded if it starts
with `http` but contains no `://`. Parameters that the VS Code Simple Browser
appends are cut off, `Nothing` if there is nothing else.
-}
urlDecodeIfEncoded : String -> Maybe String
urlDecodeIfEncoded input =
    let
        decoded =
            if String.startsWith "http" input && not (String.contains "://" input) then
                Url.percentDecode input
                    |> Maybe.withDefault input

            else
                input
    in
    cleanupVscodeSimpleBrowserUrl decoded


cleanupVscodeSimpleBrowserUrl : String -> Maybe String
cleanupVscodeSimpleBrowserUrl url =
    let
        hasVscodeReqId : Bool
        hasVscodeReqId =
            String.contains "vscodeBrowserReqId=" url

        -- If it looks like we only got params (no scheme/host/path),
        -- treat it as "missing file" and return empty string.
        isParamOnly : Bool
        isParamOnly =
            (String.startsWith "id=" url || String.startsWith "vscodeBrowserReqId=" url)
                && not (String.contains "://" url)
                && not (String.contains "/" url)

        cutBeforeVscodeParams : String -> String
        cutBeforeVscodeParams s =
            let
                needles =
                    [ "&vscodeBrowserReqId="
                    , "?vscodeBrowserReqId="
                    , "&id="
                    , "?id="
                    ]

                firstIndex : Maybe Int
                firstIndex =
                    needles
                        |> List.filterMap (\n -> String.indexes n s |> List.head)
                        |> List.minimum
            in
            case firstIndex of
                Nothing ->
                    s

                Just i ->
                    let
                        leftPart =
                            String.left i s
                    in
                    if String.endsWith "=" leftPart then
                        String.dropRight 1 leftPart

                    else
                        leftPart
    in
    if isParamOnly && hasVscodeReqId then
        Nothing

    else
        Just <|
            if hasVscodeReqId then
                cutBeforeVscodeParams url

            else
                url


{-| Format an epoch-millisecond timestamp as `DD.MM.YYYY HH:MM`, in UTC (no
user-local timezone is plumbed through the app anywhere yet).
-}
formatDate : Int -> String
formatDate ms =
    let
        posix =
            Time.millisToPosix ms

        pad n =
            n |> String.fromInt |> String.padLeft 2 '0'

        month =
            [ Time.Jan, Time.Feb, Time.Mar, Time.Apr, Time.May, Time.Jun, Time.Jul, Time.Aug, Time.Sep, Time.Oct, Time.Nov, Time.Dec ]
                |> List.Extra.elemIndex (Time.toMonth Time.utc posix)
                |> Maybe.withDefault 0
                |> (+) 1
    in
    pad (Time.toDay Time.utc posix)
        ++ "."
        ++ pad month
        ++ "."
        ++ String.fromInt (Time.toYear Time.utc posix)
        ++ " "
        ++ pad (Time.toHour Time.utc posix)
        ++ ":"
        ++ pad (Time.toMinute Time.utc posix)


{-| An option of a quiz, survey or task list: the `input` is named by the
content with the `id` via `aria-labelledby`. The content is no `label`, since
it might contain images or scripts, which must not toggle the input.
-}
labeledOption : String -> (Attribute a -> Html msg) -> List (Html msg) -> Html msg
labeledOption id input body =
    Html.div [ Attr.class "lia-label lia-label--top" ]
        [ input (A11y_Aria.labelledBy id)
        , Html.div [ Attr.id id, Attr.style "width" "100%" ] body
        ]


{-| The focusable element of a dropdown (select-only combobox), named by
`label`, the keyboard is handled by `typescript/liascript/combobox.ts`.
-}
combobox : String -> Bool -> Bool -> Attribute msg -> List (Attribute msg)
combobox listID open disabled label =
    [ Attr.class "lia-dropdown__selected"
    , Attr.tabindex 0
    , A11y_Role.comboBox
    , A11y_Aria.expanded open
    , A11y_Aria.hasListBoxPopUp
    , A11y_Aria.controls [ listID ]
    , label
    , A11y_Aria.disabled disabled
    ]


{-| The list of a dropdown, it is removed from the accessibility tree while it
is closed, otherwise the options would be read as the value of the combobox.
-}
dropdownList : String -> Bool -> List (Attribute msg) -> List (Attribute msg)
dropdownList listID open attributes =
    Attr.id listID
        :: A11y_Role.listBox
        :: (if open then
                attributes

            else
                A11y_Aria.hidden True :: Attr.attribute "inert" "" :: attributes
           )


{-| Attributes of a link that opens in a new tab, the hint (`newTabHint`) is
read as its description.
-}
newTab : List (Attribute msg)
newTab =
    [ Attr.target "_blank", A11y_Aria.describedBy [ newTabID ] ]


{-| The hidden hint "opens in a new tab", it exists once in the course view.
-}
newTabHint : Lang -> Html msg
newTabHint lang =
    Html.span [ Attr.id newTabID, Attr.hidden True ] [ Html.text (baseNewTab lang) ]


newTabID : String
newTabID =
    "lia-new-tab"
