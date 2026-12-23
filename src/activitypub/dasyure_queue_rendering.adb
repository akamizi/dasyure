with Dasyure_Quote_Helpers;
with Dasyure_Quotes;
with Dasyure_JSON;
separate (Dasyure_Queue)
   function Msg_Note
     (Config      : Dasyure_Server_Config.Server_Config;
      User        : Dasyure_Storage.User;
      Content     : String;
      Scope       : String;
      In_Reply_To : String;
      Published   : String;
      Lang        : String;
      Attachments : String;
      Content_Type : String := "text/markdown";
      Community    : String := "";
      Group        : String := "")
      return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
      ID : constant String := To_String (User.Actor) & "/p/" & Tid;
      To_List : Dasyure_JSON.Value := Create_Array;
      CC_List : Dasyure_JSON.Value := Create_Array;
      Tag_List : Dasyure_JSON.Value := Create_Array;
      Auto_Attach : Dasyure_JSON.Value := Create_Array;
      Replies_Summary : Dasyure_JSON.Value := Create_Object;
      Msg : Dasyure_JSON.Value :=
        Msg_Base
          (User,
           "Note",
           ID,
           "",
           (if Published = "" then "@now" else Published),
           Dasyure_JSON.Create_Null);
      IRT : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      --  A new thread's context is its collection (FEP-f228); one whose
      --  id is not a post of the user keeps the old name.
      Context : Unbounded_String := To_Unbounded_String
        (if Dasyure_Thread_Backfill.Context_Of (To_String (User.Actor), ID) /= ""
         then Dasyure_Thread_Backfill.Context_Of (To_String (User.Actor), ID)
         else ID & "#ctxt");
      Reply_Audience : Unbounded_String := Null_Unbounded_String;
      Inherited_Group_Language : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Inherited_Group_Language_Code : Unbounded_String :=
        Null_Unbounded_String;
      Language_Action :
        Dasyure_Language_Helpers.Outbound_Language_Action :=
          Dasyure_Language_Helpers.Omit_Language;
      Normal_Scope : constant String := Ada.Characters.Handling.To_Lower (Scope);
      Private_Scope : constant Boolean :=
        Dasyure_Note_Audience_Helpers.Scope_Is_Private (Normal_Scope);
      Lang_Key : constant String :=
        Dasyure_Language_Helpers.Language_Code
          (Lang, To_String (User.Post_Langs));
      Normal_Content_Type : constant String :=
        Normalized_Content_Type (Content_Type);
      Formatted_Content : Unbounded_String := Null_Unbounded_String;
      Community_Post : Boolean := False;
   begin
      if In_Reply_To /= "" then
         declare
            Fetch_Status : constant Integer :=
              Timeline_Request (Config, User, In_Reply_To);
            Parent : Dasyure_JSON.Value;
            Parent_Found : Boolean := False;
            Fetch_OK : constant Boolean := Fetch_Status in 200 .. 299;
            Parent_Source : Unbounded_String :=
              To_Unbounded_String ("not-found");
            Parent_Resolution_Status : Integer := 404;
         begin
            IRT := Create (In_Reply_To);
            Parent_Found := Dasyure_Storage.Get_Object
              (Config, In_Reply_To, Parent);
            Parent_Source :=
              To_Unbounded_String
                ((if not Parent_Found then "not-found"
                  elsif Fetch_OK then "storage-after-successful-fetch"
                  else "storage-cache-after-fetch-failure"));
            Parent_Resolution_Status := (if Parent_Found then 200 else 404);
            Dasyure_Log.Debug_XULF
               (Context => "queue.note",
                Event   => "reply-parent-fetch",
               Reason  => "reply-requested",
               File    => "src/activitypub/dasyure_queue_rendering.adb",
               Line    => 2360,
               Site    => "xulf-e3de6564-7437-4edd-b179-72ac7820443d",
               Extra   =>
                 Dasyure_Log.Field ("action", "fetch-parent")
                 & Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("actor", To_String (User.Actor))
                 & Dasyure_Log.Field ("object-id", ID)
                 & Dasyure_Log.Field ("scope", Normal_Scope)
                 & Dasyure_Log.Field ("in-reply-to", In_Reply_To)
                 & Dasyure_Log.Field ("fetch-status", Fetch_Status)
                 & Dasyure_Log.Field
                   ("fetch-ok", (if Fetch_OK then "true" else "false"))
                 & Dasyure_Log.Field
                   ("parent-found", (if Parent_Found then "true" else "false"))
                 & Dasyure_Log.Field
                   ("parent-source", To_String (Parent_Source))
                 & Dasyure_Log.Field
                   ("parent-resolution-status", Parent_Resolution_Status)
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uid,actor,object-id,scope,in-reply-to,"
                 & "fetch-status,fetch-ok,parent-found,parent-source,"
                 & "parent-resolution-status,retry");

            if Parent_Found then
               declare
                  Atto : constant String := Attributed_To (Parent);
                  Parent_Context : constant String :=
                    String_Field (Parent, "context");
                  Group_Audience : constant String :=
                    Dasyure_Groups.Federation.Reply_Audience
                      (Dasyure_Group_Port.For_Reader (Config, User), Parent);
                  Parent_Language : constant Dasyure_JSON.Value :=
                    (if Dasyure_JSON.Has_Field (Parent, "language")
                     then Dasyure_JSON.Field (Parent, "language")
                     else Dasyure_JSON.Create_Null);
               begin
                  Reply_Audience := To_Unbounded_String (Group_Audience);
                  if Group_Audience /= ""
                    and then Dasyure_JSON.Kind (Parent_Language) /= Dasyure_JSON.Null_Value
                  then
                     Inherited_Group_Language := Parent_Language;
                     declare
                        Candidate : constant String :=
                          (if Dasyure_JSON.Kind (Parent_Language) = Dasyure_JSON.String_Value
                           then String'(Dasyure_JSON.Get (Parent_Language))
                           elsif Dasyure_JSON.Kind (Parent_Language) = Dasyure_JSON.Object_Value
                           then String_Field (Parent_Language, "identifier")
                           else "");
                     begin
                        if Candidate'Length = 2 then
                           Inherited_Group_Language_Code :=
                             To_Unbounded_String
                               (Dasyure_Language_Helpers.Language_Code
                                  (Candidate, ""));
                        end if;
                     end;
                  end if;
                  Dasyure_Log.Debug_XULF
                    (Context => "queue.note",
                     Event   => "reply-parent-resolved",
                     Reason  => "parent-resolved",
                     File    => "src/activitypub/dasyure_queue_rendering.adb",
                     Line    => 2385,
                     Site    => "xulf-59f3dc1c-dff4-4cc8-98d5-03d773c78099",
                     Extra   =>
                       Dasyure_Log.Field ("action", "add-parent-recipient")
                       & Dasyure_Log.Field ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("actor", To_String (User.Actor))
                       & Dasyure_Log.Field ("object-id", ID)
                       & Dasyure_Log.Field ("scope", Normal_Scope)
                       & Dasyure_Log.Field ("in-reply-to", In_Reply_To)
                       & Dasyure_Log.Field ("fetch-status", Fetch_Status)
                       & Dasyure_Log.Field
                         ("fetch-ok", (if Fetch_OK then "true" else "false"))
                       & Dasyure_Log.Field ("parent-found", "true")
                       & Dasyure_Log.Field
                         ("parent-source", To_String (Parent_Source))
                       & Dasyure_Log.Field
                         ("parent-resolution-status",
                          Parent_Resolution_Status)
                       & Dasyure_Log.Field ("parent-id", Object_ID (Parent))
                       & Dasyure_Log.Field
                         ("parent-type", Object_Type (Parent))
                       & Dasyure_Log.Field ("parent-actor", Atto)
                       & Dasyure_Log.Field
                         ("parent-to", JSON_Debug (Object_Field (Parent, "to")))
                       & Dasyure_Log.Field
                         ("parent-cc", JSON_Debug (Object_Field (Parent, "cc")))
                       & Dasyure_Log.Field
                         ("parent-context", Parent_Context)
                       & Dasyure_Log.Field
                         ("parent-audience",
                          JSON_Debug (Object_Field (Parent, "audience")))
                       & Dasyure_Log.Field
                         ("reply-group-audience",
                          (if Group_Audience = ""
                           then "n/a" else Group_Audience))
                       & Dasyure_Log.Field
                         ("parent-language", JSON_Debug (Parent_Language))
                       & Dasyure_Log.Field
                         ("group-language-inherited",
                          (if Group_Audience /= ""
                             and then Dasyure_JSON.Kind (Parent_Language) /= Dasyure_JSON.Null_Value
                           then "true" else "false"))
                       & Dasyure_Log.Field
                         ("parent-public-to",
                          (if Value_Contains
                             (Object_Field (Parent, "to"), Public_Address)
                           then "true" else "false"))
                       & Dasyure_Log.Field
                         ("parent-public-cc",
                          (if Value_Contains
                             (Object_Field (Parent, "cc"), Public_Address)
                          then "true" else "false"))
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "action,uid,actor,object-id,scope,in-reply-to,"
                       & "fetch-status,fetch-ok,parent-found,parent-source,"
                       & "parent-resolution-status,parent-id,parent-type,"
                       & "parent-actor,parent-to,parent-cc,parent-context,"
                       & "parent-audience,reply-group-audience,"
                       & "parent-language,group-language-inherited,"
                       & "parent-public-to,parent-public-cc,retry");
                  Append_Unique_JSON (To_List, Atto);
                  Add_Reply_Mention_Tag (Config, Atto, Tag_List);

                  if Group_Audience /= "" then
                     Append_Unique_JSON (To_List, Group_Audience);
                     Add_Reply_Mention_Tag
                       (Config, Group_Audience, Tag_List);
                  end if;

                  if Parent_Context /= "" then
                     Context := To_Unbounded_String (Parent_Context);
                  end if;

                  case Dasyure_Note_Audience_Helpers.Parent_Public_Bucket
                    (Normal_Scope,
                     Value_Contains
                       (Object_Field (Parent, "to"), Public_Address),
                     Value_Contains
                       (Object_Field (Parent, "cc"), Public_Address))
                  is
                     when Dasyure_Note_Audience_Helpers.Audience_To =>
                        Append_Unique_JSON (To_List, Public_Address);
                     when Dasyure_Note_Audience_Helpers.Audience_CC =>
                        Append_Unique_JSON (CC_List, Public_Address);
                     when Dasyure_Note_Audience_Helpers.Audience_None =>
                        null;
                  end case;
               end;
            else
               Dasyure_Log.Debug_XULF
                 (Context => "queue.note",
                  Event   => "reply-parent-missing",
                  Reason  => "object-not-found",
                  File    => "src/activitypub/dasyure_queue_rendering.adb",
                  Line    => 2447,
                  Site    => "xulf-3c7fe879-c7f2-4ea8-a0f5-16bebceffc74",
                  Extra   =>
                    Dasyure_Log.Field ("action", "compose-without-parent")
                    & Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("actor", To_String (User.Actor))
                    & Dasyure_Log.Field ("object-id", ID)
                    & Dasyure_Log.Field ("scope", Normal_Scope)
                    & Dasyure_Log.Field ("in-reply-to", In_Reply_To)
                    & Dasyure_Log.Field ("fetch-status", Fetch_Status)
                    & Dasyure_Log.Field
                      ("fetch-ok", (if Fetch_OK then "true" else "false"))
                    & Dasyure_Log.Field ("parent-found", "false")
                    & Dasyure_Log.Field
                      ("parent-source", To_String (Parent_Source))
                    & Dasyure_Log.Field
                      ("parent-resolution-status", Parent_Resolution_Status)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uid,actor,object-id,scope,in-reply-to,"
                    & "fetch-status,fetch-ok,parent-found,parent-source,"
                    & "parent-resolution-status,retry");
            end if;
         end;
      end if;

      case Dasyure_Note_Audience_Helpers.Default_Public_Bucket
        (Normal_Scope)
      is
         when Dasyure_Note_Audience_Helpers.Audience_To =>
            Append_Unique_JSON (To_List, Public_Address);
         when Dasyure_Note_Audience_Helpers.Audience_CC =>
            Append_Unique_JSON (CC_List, Public_Address);
         when Dasyure_Note_Audience_Helpers.Audience_None =>
            null;
      end case;

      case Dasyure_Note_Audience_Helpers.Default_Followers_Bucket
        (Normal_Scope)
      is
         when Dasyure_Note_Audience_Helpers.Audience_To =>
            Append_Unique_JSON
              (To_List, To_String (User.Actor) & "/followers");
         when Dasyure_Note_Audience_Helpers.Audience_CC =>
            Append_Unique_JSON
              (CC_List, To_String (User.Actor) & "/followers");
         when Dasyure_Note_Audience_Helpers.Audience_None =>
            null;
      end case;

      if Normal_Scope = "public"
        and then Value_Contains (CC_List, Public_Address)
      then
         declare
            New_CC : Dasyure_JSON.Value := Create_Array;
            Arr    : constant Dasyure_JSON.Value := Dasyure_JSON.Get (CC_List);
         begin
            for Index in 1 .. Length (Arr) loop
               declare
                  Value : constant Dasyure_JSON.Value := Get (Arr, Index);
               begin
                  if Dasyure_JSON.Kind (Value) /= Dasyure_JSON.String_Value
                    or else String'(Dasyure_JSON.Get (Value)) /= Public_Address
                  then
                     Append (New_CC, Value);
                  end if;
               end;
            end loop;

            CC_List := New_CC;
         end;
      end if;

      Formatted_Content :=
        To_Unbounded_String
          (Note_Content_With_Tags
             (Config,
              User,
              Dasyure_Emoji_Content.Apply_Emojis
                (Config,
                 Formatted_Source
                   (Content, Normal_Content_Type, Auto_Attach),
                 Tag_List),
                 Tag_List));
      --  The group chosen in the web UI is a mention the text does not
      --  show, and the first one: the post is that group's.
      if Group /= ""
        and then In_Reply_To = ""
        and then Is_Stored_Group (Config, Group)
      then
         declare
            Mention : Dasyure_JSON.Value := Create_Object;
            Kept    : Dasyure_JSON.Value := Create_Array;
         begin
            Set_Field (Mention, "type", "Mention");
            Set_Field (Mention, "href", Group);
            Set_Field
              (Mention, "name",
               Dasyure_Counter_Delivery.Handle_Of (Config, Group));
            Append (Kept, Mention);
            for Index in 1 .. Length (Tag_List) loop
               if String_Field (Get (Tag_List, Index), "href") /= Group then
                  Append (Kept, Get (Tag_List, Index));
               end if;
            end loop;
            Tag_List := Kept;
         end;
      end if;
      Append_Mention_Recipients (Tag_List, Normal_Scope, To_List, CC_List);

      --  A new post that mentions a community is a post in that community.
      --  Lemmy and NodeBB take a post only as a Page with a title, and
      --  treat a Note with no parent as nothing; the title is the first
      --  line.  A reply stays a Note: it takes the thread's title.
      if In_Reply_To = "" then
         for Index in 1 .. Length (Tag_List) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Tag_List, Index);
               Href : constant String := String_Field (Item, "href");
            begin
               if String_Field (Item, "type") = "Mention"
                 and then To_String (Reply_Audience) = ""
                 and then (Community = "" or else Href = Community)
                 and then Is_Stored_Group (Config, Href)
               then
                  Reply_Audience := To_Unbounded_String (Href);
                  Append_Unique_JSON (To_List, Href);
               end if;
            end;
         end loop;
         if To_String (Reply_Audience) /= "" then
            --  A Lemmy post lives in one community, the one its audience
            --  names.  Sent to another, that one files it under the first:
            --  every other community gets a post of its own instead.
            declare
               Mentioned : constant Dasyure_JSON.Value :=
                 Mentioned_Communities
                   (Config, With_Field (Create_Object, "tag", Tag_List));

               function Without (List : Dasyure_JSON.Value) return Dasyure_JSON.Value is
                  Kept : Dasyure_JSON.Value := Create_Array;
               begin
                  for Index in 1 .. Length (List) loop
                     declare
                        Item : constant Dasyure_JSON.Value := Get (List, Index);
                     begin
                        if Dasyure_JSON.Kind (Item) /= Dasyure_JSON.String_Value
                          or else String'(Dasyure_JSON.Get (Item)) = To_String (Reply_Audience)
                          or else not Value_Contains (Mentioned, String'(Dasyure_JSON.Get (Item)))
                        then
                           Append (Kept, Item);
                        end if;
                     end;
                  end loop;
                  return Kept;
               end Without;
            begin
               To_List := Without (To_List);
               CC_List := Without (CC_List);
            end;
            --  Public whatever the scope: Lemmy refuses a post in a
            --  community that is not.
            Community_Post := True;
            declare
               Without_Public : Dasyure_JSON.Value := Create_Array;
            begin
               for Index in 1 .. Length (CC_List) loop
                  if Dasyure_JSON.Kind (Get (CC_List, Index))
                       /= Dasyure_JSON.String_Value
                    or else String'(Dasyure_JSON.Get (Get (CC_List, Index)))
                      /= Public_Address
                  then
                     Append (Without_Public, Get (CC_List, Index));
                  end if;
               end loop;
               CC_List := Without_Public;
            end;
            Append_Unique_JSON (To_List, Public_Address);
            Append_Unique_JSON
              (CC_List, To_String (User.Actor) & "/followers");
            Dasyure_JSON.Set_Field (Msg, "type", "Page");
            Dasyure_JSON.Set_Field (Msg, "name", Page_Title (Content));
         end if;
      end if;

      --  Chosen once the community is known.  Chosen before, a new post
      --  in a community said "language":"en", a string where Lemmy reads
      --  an object, and Lemmy refused the whole post.
      Language_Action :=
        Dasyure_Language_Helpers.Select_Outbound_Language
          (Is_Group_Reply      => To_String (Reply_Audience) /= "",
           Parent_Has_Language =>
             Dasyure_JSON.Kind (Inherited_Group_Language) /= Dasyure_JSON.Null_Value,
           Author_Has_Language => Lang_Key /= "");

      Dasyure_JSON.Set_Field (Msg, "attributedTo", To_String (User.Actor));
      Msg := Dasyure_JSON.With_Field (Msg, "summary", Dasyure_JSON.Create (""));
      Formatted_Content :=
        To_Unbounded_String
          (With_Group_Footer
             (Config, To_String (Formatted_Content), To_String (Reply_Audience)));
      Dasyure_JSON.Set_Field (Msg, "content", To_String (Formatted_Content));
      Dasyure_JSON.Set_Field (Msg, "context", To_String (Context));
      Dasyure_JSON.Set_Field (Msg, "url", ID);
      Dasyure_JSON.Set_Field (Msg, "to", To_List);
      Dasyure_JSON.Set_Field (Msg, "cc", CC_List);
      --  Only a reply says what it replies to.  "inReplyTo": null on a
      --  new post made Lemmy refuse it: there the field being present at
      --  all makes the object a comment, a comment with no parent is not
      --  one, and every post to a community came back 400.
      if Dasyure_JSON.Kind (IRT) /= Dasyure_JSON.Null_Value then
         Dasyure_JSON.Set_Field (Msg, "inReplyTo", IRT);
      end if;
      if To_String (Reply_Audience) /= "" then
         Dasyure_JSON.Set_Field (Msg, "audience", To_String (Reply_Audience));
      end if;
      Dasyure_JSON.Set_Field (Msg, "tag", Tag_List);
      Dasyure_JSON.Set_Field (Msg, "sourceContent", Content);
      declare
         Source : Dasyure_JSON.Value := Create_Object;
      begin
         Dasyure_JSON.Set_Field (Source, "content", Content);
         Dasyure_JSON.Set_Field (Source, "mediaType", Normal_Content_Type);
         Dasyure_JSON.Set_Field (Msg, "source", Source);
      end;

      Dasyure_Log.Debug_XULF
         (Context => "queue.note",
         Event   => "composed",
         Reason  => "status-compose",
         File    => "src/activitypub/dasyure_queue_rendering.adb",
         Line    => 2522,
         Site    => "xulf-3f653626-9f2e-45da-8d19-2bf5c209061a",
         Extra   =>
           Dasyure_Log.Field ("action", "enqueue-local-message")
           & Dasyure_Log.Field ("uid", To_String (User.UID))
           & Dasyure_Log.Field ("actor", To_String (User.Actor))
           & Dasyure_Log.Field ("object-id", ID)
           & Dasyure_Log.Field ("object-type", "Note")
           & Dasyure_Log.Field ("scope", Normal_Scope)
           & Dasyure_Log.Field ("private-scope",
             (if Private_Scope then "true" else "false"))
           & Dasyure_Log.Field ("in-reply-to", In_Reply_To)
           & Dasyure_Log.Field ("published",
             (if Published = "" then "@now" else Published))
           & Dasyure_Log.Field
             ("language",
              (case Language_Action is
                 when Dasyure_Language_Helpers.Inherit_Parent_Language =>
                    (if To_String (Inherited_Group_Language_Code) /= ""
                     then To_String (Inherited_Group_Language_Code)
                     else "inherited-unparsed"),
                 when Dasyure_Language_Helpers.Use_Author_Language =>
                    Lang_Key,
                 when Dasyure_Language_Helpers.Omit_Language =>
                    "n/a"))
           & Dasyure_Log.Field
             ("language-source",
              (case Language_Action is
                 when Dasyure_Language_Helpers.Inherit_Parent_Language =>
                    "reply-parent",
                 when Dasyure_Language_Helpers.Use_Author_Language =>
                    "author",
                 when Dasyure_Language_Helpers.Omit_Language =>
                    "none"))
           & Dasyure_Log.Field ("to", JSON_Debug (To_List))
           & Dasyure_Log.Field ("cc", JSON_Debug (CC_List))
           & Dasyure_Log.Field
               ("audience",
                (if To_String (Reply_Audience) = ""
                 then "n/a" else To_String (Reply_Audience)))
           & Dasyure_Log.Field ("tag", JSON_Debug (Tag_List))
           & Dasyure_Log.Field ("attachments-present",
             (if Attachments /= "" then "true" else "false"))
           & Dasyure_Log.Field ("auto-attachments",
             Integer (Dasyure_JSON.Length
               (Dasyure_JSON.Value'(Dasyure_JSON.Get (Auto_Attach)))))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,uid,actor,object-id,object-type,scope,private-scope,"
           & "in-reply-to,published,language,language-source,to,cc,audience,tag,"
           & "attachments-present,"
           & "auto-attachments,retry");

      if not Private_Scope or else Community_Post then
         Dasyure_JSON.Set_Field (Replies_Summary, "id", To_String (User.Actor) & "/r/" &
            ID (ID'First + To_String (User.Actor)'Length + 3 .. ID'Last));
         Replies_Summary := Dasyure_JSON.With_Field (Replies_Summary, "type", Dasyure_JSON.Create
           ("Collection"));
         Dasyure_JSON.Set_Field (Replies_Summary, "first", Msg_Replies (User, ID));
         Dasyure_JSON.Set_Field (Msg, "replies", Replies_Summary);
      end if;

      if not Private_Scope then
         Dasyure_JSON.Set_Field (Msg, "@context", Dasyure_Quotes.Context);
         Dasyure_JSON.Set_Field
           (Msg, "interactionPolicy",
            Dasyure_Quotes.Interaction_Policy
              (To_String (User.Actor),
               Dasyure_Quote_Helpers.Policy_Of
                 (To_String (User.Quote_Policy))));
      end if;

      if Attachments /= "" then
         declare
            Extra : constant Dasyure_JSON.Value := Attachment_List (Attachments);
            Arr   : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Extra);
         begin
            for Index in 1 .. Length (Arr) loop
               Append (Auto_Attach, Get (Arr, Index));
            end loop;
         end;
      end if;

      if Dasyure_JSON.Kind (Auto_Attach) = Dasyure_JSON.Array_Value
        and then Length (Dasyure_JSON.Value'(Dasyure_JSON.Get (Auto_Attach))) > 0
      then
         Dasyure_JSON.Set_Field (Msg, "attachment", Auto_Attach);
      end if;

      if Lang_Key /= ""
        or else Dasyure_JSON.Kind (Inherited_Group_Language) /= Dasyure_JSON.Null_Value
      then
         declare
            Content_Map : Dasyure_JSON.Value := Create_Object;
            Is_Group_Reply : constant Boolean :=
              To_String (Reply_Audience) /= "";
            Effective_Lang_Key : constant String :=
              (if Is_Group_Reply
                 and then Dasyure_JSON.Kind (Inherited_Group_Language) /= Dasyure_JSON.Null_Value
               then To_String (Inherited_Group_Language_Code)
               else Lang_Key);
         begin
            if Effective_Lang_Key /= "" then
               Dasyure_JSON.Set_Field (Content_Map, Effective_Lang_Key, To_String (Formatted_Content));
               Dasyure_JSON.Set_Field (Msg, "contentMap", Content_Map);
            end if;
            --  contentMap is the ActivityStreams representation.  Aktor and
            --  some other implementations also consume the Mastodon-style
            --  scalar language field when applying inbound policy filters.
            --  A group reply inherits the parent's exact JSON extension
            --  value because group implementations disagree on its shape.
            --  If the parent has no value, the SPARK policy omits it.
            case Language_Action is
               when Dasyure_Language_Helpers.Use_Author_Language =>
                  Dasyure_JSON.Set_Field (Msg, "language", Lang_Key);
               when Dasyure_Language_Helpers.Inherit_Parent_Language =>
                  Dasyure_JSON.Set_Field (Msg, "language", Inherited_Group_Language);
               when Dasyure_Language_Helpers.Omit_Language =>
                  null;
            end case;
         end;
      end if;

      return Msg;
   end Msg_Note;
