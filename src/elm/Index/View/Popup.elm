module Index.View.Popup exposing (..)

import Accessibility.Aria as A11y_Aria
import Accessibility.Role as A11y_Role
import Html exposing (Html)
import Html.Attributes as Attr
import Html.Events as Event
import Json.Decode as JD
import Lia.Utils exposing (btnIcon)
import Library.Group as Group


groupID : String
groupID =
    "lia-popup"


{-| The abort button, which gets the focus when the popup opens, since the
action is destructive.
-}
cancelID : String
cancelID =
    "lia-popup-cancel"


{-| Id of the button that opens the popup `kind` of a course, the focus
returns there when the popup is aborted.
-}
triggerID : String -> String -> String
triggerID kind courseID =
    groupID ++ "-" ++ kind ++ "-" ++ courseID


{-| A custom message type for the popup. `abort` (Escape or the abort button)
returns the focus to the opener, `escape` only closes the popup when the
focus leaves it.
-}
view : { escape : msg, abort : msg, text : String, action : { msg : msg, text : String } } -> Html msg
view { escape, abort, text, action } =
    Html.div
        [ -- Use ARIA attributes to define the dialog.
          A11y_Role.alertDialog
        , A11y_Aria.label action.text
        , A11y_Aria.describedBy [ groupID ++ "-text" ]
        , Attr.class "lia-popup"
        , Attr.tabindex -1
        , Attr.id groupID

        -- Enter is handled by the focused button only, otherwise it would
        -- trigger the action also on abort. Escape must not close a
        -- surrounding modal as well.
        , Event.custom "keydown"
            (JD.field "key" JD.string
                |> JD.andThen
                    (\key ->
                        if key == "Escape" then
                            JD.succeed
                                { message = abort
                                , stopPropagation = True
                                , preventDefault = False
                                }

                        else
                            JD.fail "no escape"
                    )
            )
        , Group.id groupID
        , Group.blur (always escape)
        ]
        [ Html.p
            [ Attr.id (groupID ++ "-text")
            , Group.id groupID
            , Group.blur (always escape)
            , Attr.class "lia-popup__text"
            ]
            [ Html.text text ]
        , Html.button
            [ Event.onClick action.msg
            , Group.id groupID
            , Group.blur (always escape)
            , Attr.class "lia-popup__action"
            ]
            [ Html.text action.text ]
        , btnIcon
            { title = "abort"
            , tabbable = True
            , msg = Just abort
            , icon = "icon-close"
            }
            [ Attr.id cancelID
            , Group.id groupID
            , Attr.class "lia-btn--transparent px-0 py-0 lia-popup__close"
            , Group.blur (always escape)
            ]
        ]
