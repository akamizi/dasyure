with Ada.Strings.Maps;
with Stabbypossum_JSON;
separate (Stabbypossum_Queue)
   function Msg_Note
     (Config      : Stabbypossum_Server_Config.Server_Config;
      User        : Stabbypossum_Storage.User;
      Content     : String;
      Scope       : String;
      In_Reply_To : String;
      Published   : String;
      Lang        : String;
      Attachments : String;
      Content_Type : String := "text/markdown";
      Community    : String := "";
      Group        : String := "")
      return Stabbypossum_JSON.Value
   is
      use Stabbypossum_JSON;
      ID : constant String := To_String (User.Actor) & "/p/" & Tid;
      To_List : Stabbypossum_JSON.Value := Create_Array;
      CC_List : Stabbypossum_JSON.Value := Create_Array;
      Tag_List : Stabbypossum_JSON.Value := Create_Array;
      Auto_Attach : Stabbypossum_JSON.Value := Create_Array;
      Replies_Summary : Stabbypossum_JSON.Value := Create_Object;
      Msg : Stabbypossum_JSON.Value :=
        Msg_Base
          (User,
           "Note",
           ID,
           "",
           (if Published = "" then "@now" else Published),
           Stabbypossum_JSON.Create_Null);
      IRT : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      --  A new thread's context is its collection (FEP-f228); one whose
      --  id is not a post of the user keeps the old name.
      Context : Unbounded_String := To_Unbounded_String
        (if Stabbypossum_Thread_Backfill.Context_Of (To_String (User.Actor), ID) /= ""
         then Stabbypossum_Thread_Backfill.Context_Of (To_String (User.Actor), ID)
         else ID & "#ctxt");
      Reply_Audience : Unbounded_String := Null_Unbounded_String;
      Inherited_Group_Language : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      Inherited_Group_Language_Code : Unbounded_String :=
        Null_Unbounded_String;
      Language_Action :
        Stabbypossum_Language_Helpers.Outbound_Language_Action :=
          Stabbypossum_Language_Helpers.Omit_Language;
      Normal_Scope : constant String := Ada.Characters.Handling.To_Lower (Scope);
      Private_Scope : constant Boolean :=
        Stabbypossum_Note_Audience_Helpers.Scope_Is_Private (Normal_Scope);
      Lang_Key : constant String :=
        Stabbypossum_Language_Helpers.Language_Code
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
            Parent : Stabbypossum_JSON.Value;
            Parent_Found : Boolean := False;
            Fetch_OK : constant Boolean := Fetch_Status in 200 .. 299;
            Parent_Source : Unbounded_String :=
              To_Unbounded_String ("not-found");
            Parent_Resolution_Status : Integer := 404;
         begin
            IRT := Create (In_Reply_To);
            Parent_Found := Stabbypossum_Storage.Get_Object
              (Config, In_Reply_To, Parent);
            Parent_Source :=
              To_Unbounded_String
                ((if not Parent_Found then "not-found"
                  elsif Fetch_OK then "storage-after-successful-fetch"
                  else "storage-cache-after-fetch-failure"));
            Parent_Resolution_Status := (if Parent_Found then 200 else 404);
            Stabbypossum_Log.Debug_XULF
               (Context => "queue.note",
                Event   => "reply-parent-fetch",
               Reason  => "reply-requested",
               File    => "src/activitypub/stabbypossum_queue_rendering.adb",
               Line    => 2360,
               Site    => "xulf-e3de6564-7437-4edd-b179-72ac7820443d",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "fetch-parent")
                 & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                 & Stabbypossum_Log.Field ("object-id", ID)
                 & Stabbypossum_Log.Field ("scope", Normal_Scope)
                 & Stabbypossum_Log.Field ("in-reply-to", In_Reply_To)
                 & Stabbypossum_Log.Field ("fetch-status", Fetch_Status)
                 & Stabbypossum_Log.Field
                   ("fetch-ok", (if Fetch_OK then "true" else "false"))
                 & Stabbypossum_Log.Field
                   ("parent-found", (if Parent_Found then "true" else "false"))
                 & Stabbypossum_Log.Field
                   ("parent-source", To_String (Parent_Source))
                 & Stabbypossum_Log.Field
                   ("parent-resolution-status", Parent_Resolution_Status)
                 & Stabbypossum_Log.Field ("retry", "false"),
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
                    Stabbypossum_Groups.Federation.Reply_Audience
                      (Stabbypossum_Group_Port.For_Reader (Config, User), Parent);
                  Parent_Language : constant Stabbypossum_JSON.Value :=
                    (if Stabbypossum_JSON.Has_Field (Parent, "language")
                     then Stabbypossum_JSON.Field (Parent, "language")
                     else Stabbypossum_JSON.Create_Null);
               begin
                  Reply_Audience := To_Unbounded_String (Group_Audience);
                  if Group_Audience /= ""
                    and then Stabbypossum_JSON.Kind (Parent_Language) /= Stabbypossum_JSON.Null_Value
                  then
                     Inherited_Group_Language := Parent_Language;
                     declare
                        Candidate : constant String :=
                          (if Stabbypossum_JSON.Kind (Parent_Language) = Stabbypossum_JSON.String_Value
                           then String'(Stabbypossum_JSON.Get (Parent_Language))
                           elsif Stabbypossum_JSON.Kind (Parent_Language) = Stabbypossum_JSON.Object_Value
                           then String_Field (Parent_Language, "identifier")
                           else "");
                     begin
                        if Candidate'Length = 2 then
                           Inherited_Group_Language_Code :=
                             To_Unbounded_String
                               (Stabbypossum_Language_Helpers.Language_Code
                                  (Candidate, ""));
                        end if;
                     end;
                  end if;
                  Stabbypossum_Log.Debug_XULF
                    (Context => "queue.note",
                     Event   => "reply-parent-resolved",
                     Reason  => "parent-resolved",
                     File    => "src/activitypub/stabbypossum_queue_rendering.adb",
                     Line    => 2385,
                     Site    => "xulf-59f3dc1c-dff4-4cc8-98d5-03d773c78099",
                     Extra   =>
                       Stabbypossum_Log.Field ("action", "add-parent-recipient")
                       & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                       & Stabbypossum_Log.Field ("object-id", ID)
                       & Stabbypossum_Log.Field ("scope", Normal_Scope)
                       & Stabbypossum_Log.Field ("in-reply-to", In_Reply_To)
                       & Stabbypossum_Log.Field ("fetch-status", Fetch_Status)
                       & Stabbypossum_Log.Field
                         ("fetch-ok", (if Fetch_OK then "true" else "false"))
                       & Stabbypossum_Log.Field ("parent-found", "true")
                       & Stabbypossum_Log.Field
                         ("parent-source", To_String (Parent_Source))
                       & Stabbypossum_Log.Field
                         ("parent-resolution-status",
                          Parent_Resolution_Status)
                       & Stabbypossum_Log.Field ("parent-id", Object_ID (Parent))
                       & Stabbypossum_Log.Field
                         ("parent-type", Object_Type (Parent))
                       & Stabbypossum_Log.Field ("parent-actor", Atto)
                       & Stabbypossum_Log.Field
                         ("parent-to", JSON_Debug (Object_Field (Parent, "to")))
                       & Stabbypossum_Log.Field
                         ("parent-cc", JSON_Debug (Object_Field (Parent, "cc")))
                       & Stabbypossum_Log.Field
                         ("parent-context", Parent_Context)
                       & Stabbypossum_Log.Field
                         ("parent-audience",
                          JSON_Debug (Object_Field (Parent, "audience")))
                       & Stabbypossum_Log.Field
                         ("reply-group-audience",
                          (if Group_Audience = ""
                           then "n/a" else Group_Audience))
                       & Stabbypossum_Log.Field
                         ("parent-language", JSON_Debug (Parent_Language))
                       & Stabbypossum_Log.Field
                         ("group-language-inherited",
                          (if Group_Audience /= ""
                             and then Stabbypossum_JSON.Kind (Parent_Language) /= Stabbypossum_JSON.Null_Value
                           then "true" else "false"))
                       & Stabbypossum_Log.Field
                         ("parent-public-to",
                          (if Value_Contains
                             (Object_Field (Parent, "to"), Public_Address)
                           then "true" else "false"))
                       & Stabbypossum_Log.Field
                         ("parent-public-cc",
                          (if Value_Contains
                             (Object_Field (Parent, "cc"), Public_Address)
                          then "true" else "false"))
                       & Stabbypossum_Log.Field ("retry", "false"),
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

                  case Stabbypossum_Note_Audience_Helpers.Parent_Public_Bucket
                    (Normal_Scope,
                     Value_Contains
                       (Object_Field (Parent, "to"), Public_Address),
                     Value_Contains
                       (Object_Field (Parent, "cc"), Public_Address))
                  is
                     when Stabbypossum_Note_Audience_Helpers.Audience_To =>
                        Append_Unique_JSON (To_List, Public_Address);
                     when Stabbypossum_Note_Audience_Helpers.Audience_CC =>
                        Append_Unique_JSON (CC_List, Public_Address);
                     when Stabbypossum_Note_Audience_Helpers.Audience_None =>
                        null;
                  end case;
               end;
            else
               Stabbypossum_Log.Debug_XULF
                 (Context => "queue.note",
                  Event   => "reply-parent-missing",
                  Reason  => "object-not-found",
                  File    => "src/activitypub/stabbypossum_queue_rendering.adb",
                  Line    => 2447,
                  Site    => "xulf-3c7fe879-c7f2-4ea8-a0f5-16bebceffc74",
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "compose-without-parent")
                    & Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
                    & Stabbypossum_Log.Field ("object-id", ID)
                    & Stabbypossum_Log.Field ("scope", Normal_Scope)
                    & Stabbypossum_Log.Field ("in-reply-to", In_Reply_To)
                    & Stabbypossum_Log.Field ("fetch-status", Fetch_Status)
                    & Stabbypossum_Log.Field
                      ("fetch-ok", (if Fetch_OK then "true" else "false"))
                    & Stabbypossum_Log.Field ("parent-found", "false")
                    & Stabbypossum_Log.Field
                      ("parent-source", To_String (Parent_Source))
                    & Stabbypossum_Log.Field
                      ("parent-resolution-status", Parent_Resolution_Status)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,uid,actor,object-id,scope,in-reply-to,"
                    & "fetch-status,fetch-ok,parent-found,parent-source,"
                    & "parent-resolution-status,retry");
            end if;
         end;
      end if;

      case Stabbypossum_Note_Audience_Helpers.Default_Public_Bucket
        (Normal_Scope)
      is
         when Stabbypossum_Note_Audience_Helpers.Audience_To =>
            Append_Unique_JSON (To_List, Public_Address);
         when Stabbypossum_Note_Audience_Helpers.Audience_CC =>
            Append_Unique_JSON (CC_List, Public_Address);
         when Stabbypossum_Note_Audience_Helpers.Audience_None =>
            null;
      end case;

      case Stabbypossum_Note_Audience_Helpers.Default_Followers_Bucket
        (Normal_Scope)
      is
         when Stabbypossum_Note_Audience_Helpers.Audience_To =>
            Append_Unique_JSON
              (To_List, To_String (User.Actor) & "/followers");
         when Stabbypossum_Note_Audience_Helpers.Audience_CC =>
            Append_Unique_JSON
              (CC_List, To_String (User.Actor) & "/followers");
         when Stabbypossum_Note_Audience_Helpers.Audience_None =>
            null;
      end case;

      if Normal_Scope = "public"
        and then Value_Contains (CC_List, Public_Address)
      then
         declare
            New_CC : Stabbypossum_JSON.Value := Create_Array;
            Arr    : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (CC_List);
         begin
            for Index in 1 .. Length (Arr) loop
               declare
                  Value : constant Stabbypossum_JSON.Value := Get (Arr, Index);
               begin
                  if Stabbypossum_JSON.Kind (Value) /= Stabbypossum_JSON.String_Value
                    or else String'(Stabbypossum_JSON.Get (Value)) /= Public_Address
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
              Stabbypossum_Emoji_Content.Apply_Emojis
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
            Mention : Stabbypossum_JSON.Value := Create_Object;
            Kept    : Stabbypossum_JSON.Value := Create_Array;
         begin
            Set_Field (Mention, "type", "Mention");
            Set_Field (Mention, "href", Group);
            Set_Field
              (Mention, "name",
               Stabbypossum_Counter_Delivery.Handle_Of (Config, Group));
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
               Item : constant Stabbypossum_JSON.Value := Get (Tag_List, Index);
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
               Mentioned : constant Stabbypossum_JSON.Value :=
                 Mentioned_Communities
                   (Config, With_Field (Create_Object, "tag", Tag_List));

               function Without (List : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value is
                  Kept : Stabbypossum_JSON.Value := Create_Array;
               begin
                  for Index in 1 .. Length (List) loop
                     declare
                        Item : constant Stabbypossum_JSON.Value := Get (List, Index);
                     begin
                        if Stabbypossum_JSON.Kind (Item) /= Stabbypossum_JSON.String_Value
                          or else String'(Stabbypossum_JSON.Get (Item)) = To_String (Reply_Audience)
                          or else not Value_Contains (Mentioned, String'(Stabbypossum_JSON.Get (Item)))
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
               Without_Public : Stabbypossum_JSON.Value := Create_Array;
            begin
               for Index in 1 .. Length (CC_List) loop
                  if Stabbypossum_JSON.Kind (Get (CC_List, Index))
                       /= Stabbypossum_JSON.String_Value
                    or else String'(Stabbypossum_JSON.Get (Get (CC_List, Index)))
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
            declare
               Line_End : constant Natural :=
                 Ada.Strings.Fixed.Index (Content, (1 => ASCII.LF));
               First_Line : constant String :=
                 Ada.Strings.Fixed.Trim
                   ((if Line_End = 0 then Content
                     else Content (Content'First .. Line_End - 1)),
                    Ada.Strings.Both);
               Title : constant String :=
                 Ada.Strings.Fixed.Trim
                   (Ada.Strings.Fixed.Trim (First_Line, Ada.Strings.Maps.To_Set ("#*_ "), Ada.Strings.Maps.Null_Set),
                    Ada.Strings.Both);
            begin
               Stabbypossum_JSON.Set_Field (Msg, "type", "Page");
               Stabbypossum_JSON.Set_Field
                 (Msg, "name",
                  (if Title'Length > 200
                   then Title (Title'First .. Title'First + 199)
                   elsif Title = "" then "(untitled)" else Title));
            end;
         end if;
      end if;

      --  Chosen once the community is known.  Chosen before, a new post
      --  in a community said "language":"en", a string where Lemmy reads
      --  an object, and Lemmy refused the whole post.
      Language_Action :=
        Stabbypossum_Language_Helpers.Select_Outbound_Language
          (Is_Group_Reply      => To_String (Reply_Audience) /= "",
           Parent_Has_Language =>
             Stabbypossum_JSON.Kind (Inherited_Group_Language) /= Stabbypossum_JSON.Null_Value,
           Author_Has_Language => Lang_Key /= "");

      Stabbypossum_JSON.Set_Field (Msg, "attributedTo", To_String (User.Actor));
      Msg := Stabbypossum_JSON.With_Field (Msg, "summary", Stabbypossum_JSON.Create (""));
      Formatted_Content :=
        To_Unbounded_String
          (With_Group_Footer
             (Config, To_String (Formatted_Content), To_String (Reply_Audience)));
      Stabbypossum_JSON.Set_Field (Msg, "content", To_String (Formatted_Content));
      Stabbypossum_JSON.Set_Field (Msg, "context", To_String (Context));
      Stabbypossum_JSON.Set_Field (Msg, "url", ID);
      Stabbypossum_JSON.Set_Field (Msg, "to", To_List);
      Stabbypossum_JSON.Set_Field (Msg, "cc", CC_List);
      --  Only a reply says what it replies to.  "inReplyTo": null on a
      --  new post made Lemmy refuse it: there the field being present at
      --  all makes the object a comment, a comment with no parent is not
      --  one, and every post to a community came back 400.
      if Stabbypossum_JSON.Kind (IRT) /= Stabbypossum_JSON.Null_Value then
         Stabbypossum_JSON.Set_Field (Msg, "inReplyTo", IRT);
      end if;
      if To_String (Reply_Audience) /= "" then
         Stabbypossum_JSON.Set_Field (Msg, "audience", To_String (Reply_Audience));
      end if;
      Stabbypossum_JSON.Set_Field (Msg, "tag", Tag_List);
      Stabbypossum_JSON.Set_Field (Msg, "sourceContent", Content);
      declare
         Source : Stabbypossum_JSON.Value := Create_Object;
      begin
         Stabbypossum_JSON.Set_Field (Source, "content", Content);
         Stabbypossum_JSON.Set_Field (Source, "mediaType", Normal_Content_Type);
         Stabbypossum_JSON.Set_Field (Msg, "source", Source);
      end;

      Stabbypossum_Log.Debug_XULF
         (Context => "queue.note",
         Event   => "composed",
         Reason  => "status-compose",
         File    => "src/activitypub/stabbypossum_queue_rendering.adb",
         Line    => 2522,
         Site    => "xulf-3f653626-9f2e-45da-8d19-2bf5c209061a",
         Extra   =>
           Stabbypossum_Log.Field ("action", "enqueue-local-message")
           & Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("actor", To_String (User.Actor))
           & Stabbypossum_Log.Field ("object-id", ID)
           & Stabbypossum_Log.Field ("object-type", "Note")
           & Stabbypossum_Log.Field ("scope", Normal_Scope)
           & Stabbypossum_Log.Field ("private-scope",
             (if Private_Scope then "true" else "false"))
           & Stabbypossum_Log.Field ("in-reply-to", In_Reply_To)
           & Stabbypossum_Log.Field ("published",
             (if Published = "" then "@now" else Published))
           & Stabbypossum_Log.Field
             ("language",
              (case Language_Action is
                 when Stabbypossum_Language_Helpers.Inherit_Parent_Language =>
                    (if To_String (Inherited_Group_Language_Code) /= ""
                     then To_String (Inherited_Group_Language_Code)
                     else "inherited-unparsed"),
                 when Stabbypossum_Language_Helpers.Use_Author_Language =>
                    Lang_Key,
                 when Stabbypossum_Language_Helpers.Omit_Language =>
                    "n/a"))
           & Stabbypossum_Log.Field
             ("language-source",
              (case Language_Action is
                 when Stabbypossum_Language_Helpers.Inherit_Parent_Language =>
                    "reply-parent",
                 when Stabbypossum_Language_Helpers.Use_Author_Language =>
                    "author",
                 when Stabbypossum_Language_Helpers.Omit_Language =>
                    "none"))
           & Stabbypossum_Log.Field ("to", JSON_Debug (To_List))
           & Stabbypossum_Log.Field ("cc", JSON_Debug (CC_List))
           & Stabbypossum_Log.Field
               ("audience",
                (if To_String (Reply_Audience) = ""
                 then "n/a" else To_String (Reply_Audience)))
           & Stabbypossum_Log.Field ("tag", JSON_Debug (Tag_List))
           & Stabbypossum_Log.Field ("attachments-present",
             (if Attachments /= "" then "true" else "false"))
           & Stabbypossum_Log.Field ("auto-attachments",
             Integer (Stabbypossum_JSON.Length
               (Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Auto_Attach)))))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,uid,actor,object-id,object-type,scope,private-scope,"
           & "in-reply-to,published,language,language-source,to,cc,audience,tag,"
           & "attachments-present,"
           & "auto-attachments,retry");

      if not Private_Scope or else Community_Post then
         Stabbypossum_JSON.Set_Field (Replies_Summary, "id", To_String (User.Actor) & "/r/" &
            ID (ID'First + To_String (User.Actor)'Length + 3 .. ID'Last));
         Replies_Summary := Stabbypossum_JSON.With_Field (Replies_Summary, "type", Stabbypossum_JSON.Create
           ("Collection"));
         Stabbypossum_JSON.Set_Field (Replies_Summary, "first", Msg_Replies (User, ID));
         Stabbypossum_JSON.Set_Field (Msg, "replies", Replies_Summary);
      end if;

      if Attachments /= "" then
         declare
            Extra : constant Stabbypossum_JSON.Value := Attachment_List (Attachments);
            Arr   : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Extra);
         begin
            for Index in 1 .. Length (Arr) loop
               Append (Auto_Attach, Get (Arr, Index));
            end loop;
         end;
      end if;

      if Stabbypossum_JSON.Kind (Auto_Attach) = Stabbypossum_JSON.Array_Value
        and then Length (Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Auto_Attach))) > 0
      then
         Stabbypossum_JSON.Set_Field (Msg, "attachment", Auto_Attach);
      end if;

      if Lang_Key /= ""
        or else Stabbypossum_JSON.Kind (Inherited_Group_Language) /= Stabbypossum_JSON.Null_Value
      then
         declare
            Content_Map : Stabbypossum_JSON.Value := Create_Object;
            Is_Group_Reply : constant Boolean :=
              To_String (Reply_Audience) /= "";
            Effective_Lang_Key : constant String :=
              (if Is_Group_Reply
                 and then Stabbypossum_JSON.Kind (Inherited_Group_Language) /= Stabbypossum_JSON.Null_Value
               then To_String (Inherited_Group_Language_Code)
               else Lang_Key);
         begin
            if Effective_Lang_Key /= "" then
               Stabbypossum_JSON.Set_Field (Content_Map, Effective_Lang_Key, To_String (Formatted_Content));
               Stabbypossum_JSON.Set_Field (Msg, "contentMap", Content_Map);
            end if;
            --  contentMap is the ActivityStreams representation.  Aktor and
            --  some other implementations also consume the Mastodon-style
            --  scalar language field when applying inbound policy filters.
            --  A group reply inherits the parent's exact JSON extension
            --  value because group implementations disagree on its shape.
            --  If the parent has no value, the SPARK policy omits it.
            case Language_Action is
               when Stabbypossum_Language_Helpers.Use_Author_Language =>
                  Stabbypossum_JSON.Set_Field (Msg, "language", Lang_Key);
               when Stabbypossum_Language_Helpers.Inherit_Parent_Language =>
                  Stabbypossum_JSON.Set_Field (Msg, "language", Inherited_Group_Language);
               when Stabbypossum_Language_Helpers.Omit_Language =>
                  null;
            end case;
         end;
      end if;

      return Msg;
   end Msg_Note;
