with Dasyure_Legacy_Fields;
with Ada.Calendar;
with Ada.Characters.Handling;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNAT.MD5;
with GNAT.SHA256;

with Dasyure_Actor;
with Dasyure_Html_Sanitizer_Helpers;
with Dasyure_Markdown_Render;
with Dasyure_Mastoapi_Classification_Helpers;
with Dasyure_Queue_Common;
with Dasyure_Quote_Helpers;
with Dasyure_Quotes;
with Dasyure_URL_Helpers;
with Dasyure_String_Helpers;
with Dasyure_Log;

package body Dasyure_Status_Projection is
   use Ada.Strings.Unbounded;
   use Dasyure_JSON;
   use type Ada.Calendar.Time;
   use type Dasyure_JSON.Value_Kind;

   Public_Address : constant String :=
     "https://www.w3.org/ns/activitystreams#Public";

   --  The allowlist the rest of the server already agrees on.  Input
   --  too long for the proved sanitizer keeps nothing at all rather
   --  than passing unchecked.
   function Sanitized (Value : String) return String
   is (if Value'Length
         <= Dasyure_Html_Sanitizer_Helpers.Max_Sanitize_Input_Length
       and then Value'Last <= Natural'Last - 4096
       then Dasyure_Html_Sanitizer_Helpers.Sanitize_Content (Value)
       else "");

   --  Every projection that cannot be built says why: a null projection
   --  blocks the local timeline write that asked for it.
   function Reject
     (Where  : String;
      Reason : String;
      Ident  : String := "") return Dasyure_JSON.Value is
   begin
      Dasyure_Log.Error_XULF
        (Context => "status.projection",
         Event   => "projection-rejected",
         Reason  => Reason,
         File    => "src/storage/dasyure_status_projection.adb",
         Line    => 1,
         Site    => "xulf-8e6b1f37-4a5d-4c92-b0e8-3d7a9c2f5e64",
         Extra   =>
           Dasyure_Log.Field ("where", Where)
           & Dasyure_Log.Field ("id", (if Ident = "" then "n/a" else Ident))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields => "where,id,retry");
      return Dasyure_JSON.Create_Null;
   end Reject;

   function String_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : String := "") return String
     renames Dasyure_Queue_Common.String_Field;

   function Object_Field
     (Object : Dasyure_JSON.Value;
      Name   : String) return Dasyure_JSON.Value
     renames Dasyure_Queue_Common.Object_Field;

   function Boolean_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : Boolean := False) return Boolean
     renames Dasyure_Queue_Common.Boolean_Field;

   function Empty_JSON_Array return Dasyure_JSON.Value is
   begin
      return Dasyure_JSON.Create_Array;
   end Empty_JSON_Array;


   function Tag_Fields (Object : Dasyure_JSON.Value) return Dasyure_JSON.Value is
      Tags : constant Dasyure_JSON.Value := Array_Field (Object, "tag");
      Mentions, Hashtags, Emojis : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Result : Dasyure_JSON.Value := Create_Object;
   begin
      for Index in 1 .. Length (Tags) loop
         declare
            Tag : constant Dasyure_JSON.Value := Get (Tags, Index);
            Kind : constant String := String_Field (Tag, "type");
            Raw_Name : constant String := String_Field (Tag, "name");
            Name : constant String :=
              (if Kind = "Mention"
               then Dasyure_String_Helpers.Strip_Surrounding_At_Signs (Raw_Name)
               elsif Kind = "Hashtag"
               then Dasyure_String_Helpers.Strip_Leading_Hashes (Raw_Name)
               else Dasyure_String_Helpers.Strip_Surrounding_Colons (Raw_Name));
            URL : constant String :=
              (if Kind = "Emoji"
               then String_Field (Object_Field (Tag, "icon"), "url")
               else String_Field (Tag, "href"));
            Item : Dasyure_JSON.Value := Create_Object;
         begin
            if Name /= "" and then URL /= "" then
               if Kind = "Mention" then
                  Dasyure_JSON.Set_Field (Item, "id", Ada.Strings.Fixed.Trim
                       (Natural'Image (Length (Mentions)), Ada.Strings.Both));
                  Dasyure_JSON.Set_Field (Item, "username", Name);
                  Dasyure_JSON.Set_Field (Item, "acct", Name);
                  Dasyure_JSON.Set_Field (Item, "url", URL);
                  Append (Mentions, Item);
               elsif Kind = "Hashtag" then
                  Dasyure_JSON.Set_Field (Item, "name", Name);
                  Dasyure_JSON.Set_Field (Item, "url", URL);
                  Append (Hashtags, Item);
               elsif Kind = "Emoji" then
                  Dasyure_JSON.Set_Field (Item, "shortcode", Name);
                  Dasyure_JSON.Set_Field (Item, "url", URL);
                  Dasyure_JSON.Set_Field (Item, "static_url", URL);
                  Dasyure_JSON.Set_Field (Item, "visible_in_picker", True);
                  Item := Dasyure_JSON.With_Field (Item, "category", Dasyure_JSON.Create (
                    "Emojis"));
                  Append (Emojis, Item);
               end if;
            end if;
         end;
      end loop;
      Dasyure_JSON.Set_Field (Result, "mentions", Mentions);
      Dasyure_JSON.Set_Field (Result, "tags", Hashtags);
      Dasyure_JSON.Set_Field (Result, "emojis", Emojis);
      return Result;
   end Tag_Fields;

   function Actor_ID (Object : Dasyure_JSON.Value) return String is
      Attributed : constant Dasyure_JSON.Value := Object_Field (Object, "attributedTo");
   begin
      if Dasyure_JSON.Kind (Attributed) = Dasyure_JSON.String_Value then
         return Dasyure_JSON.Get (Attributed);
      elsif Dasyure_JSON.Kind (Attributed) = Dasyure_JSON.Object_Value then
         return String_Field (Attributed, "id");
      elsif Dasyure_JSON.Kind (Attributed) = Dasyure_JSON.Array_Value then
         --  PeerTube names the uploader and the channel: the author is the
         --  Person, the channel is only where the video lives.
         for Index in 1 .. Length (Attributed) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Attributed, Index);
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
                 and then String_Field (Item, "type") = "Person"
                 and then String_Field (Item, "id") /= ""
               then
                  return String_Field (Item, "id");
               end if;
            end;
         end loop;
      end if;
      return String_Field (Object, "actor");
   end Actor_ID;

   function Contains (Value : Dasyure_JSON.Value; Needle : String) return Boolean is
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
         return String'(Dasyure_JSON.Get (Value)) = Needle;
      elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
         declare
            Items : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
         begin
            for Index in 1 .. Length (Items) loop
               if Dasyure_JSON.Kind (Get (Items, Index)) = Dasyure_JSON.String_Value
                 and then String'(Dasyure_JSON.Get (Get (Items, Index))) = Needle
               then
                  return True;
               end if;
            end loop;
         end;
      end if;
      return False;
   end Contains;

   function Visibility (Object : Dasyure_JSON.Value) return String is
      Actor : constant String := Actor_ID (Object);
      Followers : constant String := Actor & "/followers";
      Public_To : constant Boolean :=
        Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (Object, "to")
        and then Contains (Dasyure_JSON.Field (Object, "to"), Public_Address);
      Public_CC : constant Boolean :=
        Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (Object, "cc")
        and then Contains (Dasyure_JSON.Field (Object, "cc"), Public_Address);
      Followers_To : constant Boolean :=
        Actor /= ""
        and then Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (Object, "to")
        and then Contains (Dasyure_JSON.Field (Object, "to"), Followers);
   begin
      if Public_To then
         return "public";
      elsif Public_CC then
         return "unlisted";
      elsif Followers_To then
         return "private";
      else
         return "direct";
      end if;
   end Visibility;

   function Status_ID (Object : Dasyure_JSON.Value) return String is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      ID : constant String := String_Field (Object, "id");
      Published : constant String := String_Field (Object, "published");
      Stamp : Long_Long_Integer := 0;
   begin
      if Published'Length >= 19 then
         Stamp := Long_Long_Integer
           (Dasyure_Queue_Common.Parse_ISO_UTC (Published) - Epoch);
      end if;
      return Ada.Strings.Fixed.Trim
        (Long_Long_Integer'Image (Stamp), Ada.Strings.Left)
        & GNAT.MD5.Digest (ID);
   exception
      when others =>
         return "0" & GNAT.MD5.Digest (ID);
   end Status_ID;

   function Account_From_User
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User) return Dasyure_JSON.Value
   is
      Actor : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Result : Dasyure_JSON.Value := Create_Object;
      Actor_ID_Value : constant String := To_String (User.Actor);
      Avatar : constant String :=
        (if To_String (User.Avatar) = ""
         then To_String (Config.Baseurl) & "/static/dasyure/default-icon.png"
         else To_String (User.Avatar));
      Host : constant String :=
        Dasyure_URL_Helpers.Hostname_From_URL (Actor_ID_Value);
   begin
      Actor := Read
        (Dasyure_Actor.Actor_JSON (User, Config));
      Dasyure_JSON.Set_Field (Result, "id", GNAT.MD5.Digest (Actor_ID_Value));
      Dasyure_JSON.Set_Field (Result, "username", To_String (User.UID));
      Dasyure_JSON.Set_Field (Result, "display_name",
         (if To_String (User.Name) = ""
          then To_String (User.UID) else To_String (User.Name)));
      Dasyure_JSON.Set_Field (Result, "acct",
         To_String (User.UID) & (if Host = "" then "" else "@" & Host));
      Dasyure_JSON.Set_Field (Result, "created_at", To_String (User.Published));
      Dasyure_JSON.Set_Field (Result, "last_status_at", To_String (User.Published));
      Dasyure_JSON.Set_Field (Result, "note", To_String (User.Bio));
      Dasyure_JSON.Set_Field (Result, "url", Actor_ID_Value);
      Dasyure_JSON.Set_Field (Result, "uri", Actor_ID_Value);
      Dasyure_JSON.Set_Field (Result, "locked", User.Approve_Followers);
      Dasyure_JSON.Set_Field (Result, "bot", User.Bot);
      Dasyure_JSON.Set_Field (Result, "discoverable", True);
      Dasyure_JSON.Set_Field (Result, "indexable", User.Indexable);
      Dasyure_JSON.Set_Field (Result, "group", False);
      Dasyure_JSON.Set_Field (Result, "avatar", Avatar);
      Dasyure_JSON.Set_Field (Result, "avatar_static", Avatar);
      Dasyure_JSON.Set_Field (Result, "header", To_String (User.Header));
      Dasyure_JSON.Set_Field (Result, "header_static", To_String (User.Header));
      Dasyure_JSON.Set_Field (Result, "followers_count", Integer'(0));
      Dasyure_JSON.Set_Field (Result, "following_count", Integer'(0));
      Dasyure_JSON.Set_Field (Result, "statuses_count", Integer'(0));
      Dasyure_JSON.Set_Field (Result, "fields", Array_Field (Actor, "attachment"));
      Dasyure_JSON.Set_Field (Result, "emojis", Dasyure_JSON.Field (Tag_Fields (Actor), "emojis"));
      return Result;
   exception
      when Error : others =>
         return Reject
           ("Account_From_User",
            "exception-" & Ada.Exceptions.Exception_Name (Error),
            To_String (User.UID));
   end Account_From_User;

   function Account_From_Actor (Actor : Dasyure_JSON.Value) return Dasyure_JSON.Value is
      Result : Dasyure_JSON.Value := Create_Object;
      ID : constant String := String_Field (Actor, "id");
      Username : constant String := String_Field (Actor, "preferredUsername");
      Host : constant String := Dasyure_URL_Helpers.Hostname_From_URL (ID);
      Icon : constant Dasyure_JSON.Value := Object_Field (Actor, "icon");
      Image : constant Dasyure_JSON.Value := Object_Field (Actor, "image");
      Avatar : constant String := String_Field (Icon, "url");
      Header : constant String := String_Field (Image, "url");
      Kind : constant String := String_Field (Actor, "type");
   begin
      if Dasyure_JSON.Kind (Actor) /= Dasyure_JSON.Object_Value or else ID = ""
        or else Username = ""
      then
         return Reject
           ("Account_From_Actor",
            (if Dasyure_JSON.Kind (Actor) /= Dasyure_JSON.Object_Value
             then "actor-not-an-object"
             elsif ID = "" then "actor-id-missing"
             else "actor-preferred-username-missing"),
            ID);
      end if;
      Dasyure_JSON.Set_Field (Result, "id", GNAT.MD5.Digest (ID));
      Dasyure_JSON.Set_Field (Result, "username", Username);
      Dasyure_JSON.Set_Field (Result, "display_name",
         (if String_Field (Actor, "name") = "" then Username
          else String_Field (Actor, "name")));
      Dasyure_JSON.Set_Field (Result, "acct", Username & (if Host = "" then "" else "@" & Host));
      Dasyure_JSON.Set_Field (Result, "created_at", String_Field (Actor, "published"));
      Dasyure_JSON.Set_Field (Result, "last_status_at", String_Field (Actor, "published"));
      Dasyure_JSON.Set_Field (Result, "note", String_Field (Actor, "summary"));
      Dasyure_JSON.Set_Field (Result, "url", (if String_Field (Actor, "url") = "" then ID
                  else String_Field (Actor, "url")));
      Dasyure_JSON.Set_Field (Result, "uri", ID);
      Dasyure_JSON.Set_Field (Result, "locked", Boolean_Field (Actor, "manuallyApprovesFollowers"));
      Dasyure_JSON.Set_Field (Result, "bot", Kind in "Service" | "Application");
      Dasyure_JSON.Set_Field (Result, "discoverable", Boolean_Field (Actor, "discoverable"));
      Dasyure_JSON.Set_Field (Result, "indexable", Boolean_Field (Actor, "indexable"));
      Dasyure_JSON.Set_Field (Result, "group", Kind = "Group");
      Dasyure_JSON.Set_Field (Result, "avatar", Avatar);
      Dasyure_JSON.Set_Field (Result, "avatar_static", Avatar);
      Dasyure_JSON.Set_Field (Result, "header", Header);
      Dasyure_JSON.Set_Field (Result, "header_static", Header);
      Dasyure_JSON.Set_Field (Result, "followers_count", Integer'(0));
      Dasyure_JSON.Set_Field (Result, "following_count", Integer'(0));
      Dasyure_JSON.Set_Field (Result, "statuses_count", Integer'(0));
      Dasyure_JSON.Set_Field (Result, "fields", Array_Field (Actor, "attachment"));
      Dasyure_JSON.Set_Field (Result, "emojis", Dasyure_JSON.Field (Tag_Fields (Actor), "emojis"));
      return Result;
   exception
      when Error : others =>
         return Reject
           ("Account_From_Actor",
            "exception-" & Ada.Exceptions.Exception_Name (Error), ID);
   end Account_From_Actor;

   function Media_From_Object (Object : Dasyure_JSON.Value) return Dasyure_JSON.Value is
      Attachments : constant Dasyure_JSON.Value := Array_Field (Object, "attachment");
      Result : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      ID : constant String := String_Field (Object, "id");
      Count : Natural := 0;
   begin
      for Index in 1 .. Length (Attachments) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Attachments, Index);
            Raw_URL : constant String :=
              (if String_Field (Item, "href") /= ""
               then String_Field (Item, "href") else String_Field (Item, "url"));
            URL : constant String :=
              (if Raw_URL'Length > 0 and then Raw_URL (Raw_URL'First) = '/'
               and then Dasyure_URL_Helpers
                 .Site_Relative_Resolution_Input_Accepted (ID, Raw_URL)
               then Dasyure_URL_Helpers.Resolve_Site_Relative_URL (ID, Raw_URL)
               else Raw_URL);
            Media : constant String := String_Field (Item, "mediaType");
            Kind : constant String :=
              (if Media'Length >= 6 and then Media (Media'First .. Media'First + 5) = "image/"
               then "image"
               elsif Media'Length >= 6 and then Media (Media'First .. Media'First + 5) = "video/"
               then "video"
               elsif Media'Length >= 6 and then Media (Media'First .. Media'First + 5) = "audio/"
               then "audio"
               else "");
         begin
            if URL /= "" and then Kind /= "" then
               declare
                  Projection : Dasyure_JSON.Value := Create_Object;
               begin
                  Dasyure_JSON.Set_Field (Projection, "id", ID & "_" & Ada.Strings.Fixed.Trim
                       (Natural'Image (Count), Ada.Strings.Left));
                  Dasyure_JSON.Set_Field (Projection, "url", URL);
                  Dasyure_JSON.Set_Field (Projection, "preview_url", URL);
                  Dasyure_JSON.Set_Field (Projection, "remote_url", URL);
                  Dasyure_JSON.Set_Field (Projection, "description", String_Field (Item, "name"));
                  Dasyure_JSON.Set_Field (Projection, "type", Kind);
                  Append (Result, Projection);
                  Count := Count + 1;
               end;
            end if;
         end;
      end loop;
      return Result;
   end Media_From_Object;


   procedure Set_Runtime_Fields
     (Projection             : in out Dasyure_JSON.Value;
      Account                : Dasyure_JSON.Value;
      Media_Attachments      : Dasyure_JSON.Value;
      Mentions               : Dasyure_JSON.Value;
      Tags                   : Dasyure_JSON.Value;
      Emojis                 : Dasyure_JSON.Value;
      Reactions              : Dasyure_JSON.Value;
      Poll                   : Dasyure_JSON.Value;
      Status_ID              : String;
      Visibility             : String;
      In_Reply_To_ID         : String;
      In_Reply_To_Account_ID : String;
      Favourites_Count       : Natural;
      Favourited             : Boolean;
      Reblogs_Count          : Natural;
      Reblogged              : Boolean;
      Replies_Count          : Natural;
      Dislikes_Count         : Natural;
      Disliked               : Boolean;
      Bookmarked             : Boolean;
      Pinned                 : Boolean)
   is
   begin
      Dasyure_JSON.Set_Field (Projection, "id", Status_ID);
      Dasyure_JSON.Set_Field (Projection, "account", Account);
      Dasyure_JSON.Set_Field (Projection, "visibility", Visibility);
      Dasyure_JSON.Set_Field (Projection, "media_attachments", Media_Attachments);
      Dasyure_JSON.Set_Field (Projection, "mentions", Mentions);
      Dasyure_JSON.Set_Field (Projection, "tags", Tags);
      Dasyure_JSON.Set_Field (Projection, "emojis", Emojis);
      Dasyure_JSON.Set_Field (Projection, "reactions", Reactions);
      Dasyure_JSON.Set_Field (Projection, "favourites_count", Integer (Favourites_Count));
      Dasyure_JSON.Set_Field (Projection, "favourited", Favourited);
      Dasyure_JSON.Set_Field (Projection, "reblogs_count", Integer (Reblogs_Count));
      Dasyure_JSON.Set_Field (Projection, "reblogged", Reblogged);
      Dasyure_JSON.Set_Field (Projection, "replies_count", Integer (Replies_Count));
      Dasyure_JSON.Set_Field
        (Projection, "dislikes_count", Integer (Dislikes_Count));
      Dasyure_JSON.Set_Field (Projection, "disliked", Disliked);
      --  Membership arrays maintained by local-delivery counter deltas; the
      --  counts above are kept equal to their lengths by the merge.
      if not Dasyure_JSON.Has_Field (Projection, "instance_starred_by") then
         Dasyure_JSON.Set_Field
           (Projection, "instance_starred_by", Empty_JSON_Array);
      end if;
      if not Dasyure_JSON.Has_Field (Projection, "instance_reblogged_by") then
         Dasyure_JSON.Set_Field
           (Projection, "instance_reblogged_by", Empty_JSON_Array);
      end if;
      if not Dasyure_JSON.Has_Field (Projection, "instance_replies") then
         Dasyure_JSON.Set_Field
           (Projection, "instance_replies", Empty_JSON_Array);
      end if;
      if not Dasyure_JSON.Has_Field (Projection, "instance_disliked_by") then
         Dasyure_JSON.Set_Field
           (Projection, "instance_disliked_by", Empty_JSON_Array);
      end if;
      Set_Nullable_String (Projection, "in_reply_to_id", In_Reply_To_ID);
      Set_Nullable_String
        (Projection, "in_reply_to_account_id", In_Reply_To_Account_ID);
      Dasyure_JSON.Set_Field (Projection, "poll", Poll);
      Dasyure_JSON.Set_Field (Projection, "bookmarked", Bookmarked);
      Dasyure_JSON.Set_Field (Projection, "pinned", Pinned);
   end Set_Runtime_Fields;

   function Poll_Fields (Object : Dasyure_JSON.Value) return Dasyure_JSON.Value is
      End_Date : constant String :=
        (if String_Field (Object, "endTime") /= ""
         then String_Field (Object, "endTime")
         else String_Field (Object, "closed"));
      Multiple : constant Boolean :=
        Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
          and then Dasyure_JSON.Has_Field (Object,
          "anyOf");
      Source : constant Dasyure_JSON.Value :=
        Array_Field (Object, (if Multiple then "anyOf" else "oneOf"));
      Options : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Votes : Natural := 0;
      Result : Dasyure_JSON.Value := Create_Object;
   begin
      if String_Field (Object, "type") /= "Question" or else End_Date = "" then
         return Dasyure_JSON.Create_Null;
      end if;
      for Index in 1 .. Length (Source) loop
         declare
            Option : constant Dasyure_JSON.Value := Get (Source, Index);
            Name : constant String := String_Field (Option, "name");
            Count : constant Natural := Dasyure_Queue_Common.Natural_Field
              (Object_Field (Option, "replies"), "totalItems", 0);
            Item : Dasyure_JSON.Value := Create_Object;
         begin
            if Name /= "" then
               Votes := Votes + Natural'Min (Count, Natural'Last - Votes);
               Dasyure_JSON.Set_Field (Item, "title", Name);
               Dasyure_JSON.Set_Field (Item, "votes_count", Count);
               Append (Options, Item);
            end if;
         end;
      end loop;
      Dasyure_JSON.Set_Field (Result, "id", Status_ID (Object));
      Dasyure_JSON.Set_Field (Result, "expires_at",
        Dasyure_Mastoapi_Classification_Helpers.Masto_Date_From_ISO (End_Date));
      Dasyure_JSON.Set_Field (Result, "expired", String_Field (Object, "closed") /= "");
      Dasyure_JSON.Set_Field (Result, "multiple", Multiple);
      Dasyure_JSON.Set_Field (Result, "options", Options);
      Dasyure_JSON.Set_Field (Result, "votes_count", Votes);
      Dasyure_JSON.Set_Field (Result, "emojis", Empty_JSON_Array);
      --  Shared materializations contain no viewer's private vote history.
      Dasyure_JSON.Set_Field (Result, "voted", False);
      Dasyure_JSON.Set_Field (Result, "own_votes", Empty_JSON_Array);
      return Result;
   end Poll_Fields;

   --  cmark-gfm's autolink reads "@uriel@x.example" as an @ before an
   --  e-mail address and links the address alone, so a mention in a post
   --  written in Markdown reached the local reader as a broken mailto
   --  link.  Before rendering, the second @ of each mention becomes a
   --  private-use character the autolink cannot read as an address;
   --  after it, each mention is linked the way it was sent to other
   --  instances, from the object's own Mention tags.  The result is
   --  sanitized like any other content.
   Mention_Mark : constant String :=
     Character'Val (16#EE#) & Character'Val (16#80#) & Character'Val (16#80#);

   function Protect_Mentions (Source : String) return String is
      Result : Unbounded_String;
      Pos    : Natural := Source'First;
   begin
      if Ada.Strings.Fixed.Index (Source, Mention_Mark) /= 0 then
         return Source;
      end if;
      while Pos <= Source'Last loop
         if Source (Pos) = '@'
           and then Pos < Source'Last
           and then Dasyure_String_Helpers.Is_Hashtag_Character
             (Source (Pos + 1))
         then
            declare
               Last : constant Positive :=
                 Dasyure_String_Helpers.Mention_User_Last (Source, Pos + 1) + 1;
            begin
               if Last < Source'Last
                 and then Source (Last) = '@'
                 and then Dasyure_String_Helpers.Is_Mention_Host_Character
                   (Source (Last + 1))
               then
                  Append (Result, Source (Pos .. Last - 1) & Mention_Mark);
               else
                  Append (Result, Source (Pos .. Last - 1));
               end if;
               Pos := Last + (if Last < Source'Last and then Source (Last) = '@'
                                and then Dasyure_String_Helpers
                                  .Is_Mention_Host_Character (Source (Last + 1))
                              then 1 else 0);
            end;
         else
            Append (Result, Source (Pos));
            Pos := Pos + 1;
         end if;
      end loop;
      return To_String (Result);
   end Protect_Mentions;

   function Link_Mentions
     (HTML   : String;
      Object : Dasyure_JSON.Value) return String
   is
      Result : Unbounded_String;
      Pos    : Natural := HTML'First;

      --  The href of the Mention tag named Name, or "".
      function Mention_Href (Name : String) return String is
         Tags : constant Dasyure_JSON.Value := Array_Field (Object, "tag");
         Want : constant String := Ada.Characters.Handling.To_Lower (Name);
      begin
         for Index in 1 .. Dasyure_JSON.Length (Tags) loop
            declare
               Tag : constant Dasyure_JSON.Value :=
                 Dasyure_JSON.Get (Tags, Index);
            begin
               if String_Field (Tag, "type") = "Mention"
                 and then Ada.Characters.Handling.To_Lower
                   (String_Field (Tag, "name")) = Want
               then
                  return String_Field (Tag, "href");
               end if;
            end;
         end loop;
         return "";
      end Mention_Href;
   begin
      while Pos <= HTML'Last loop
         declare
            Mark : constant Natural :=
              Ada.Strings.Fixed.Index (HTML (Pos .. HTML'Last), Mention_Mark);
         begin
            exit when Mark = 0;
            declare
               --  "@user" before the mark, "host" after it.
               User_First : Natural := Mark;
               Host_Last  : Natural := Mark + Mention_Mark'Length - 1;
            begin
               while User_First > Pos
                 and then
                   (Dasyure_String_Helpers.Is_Hashtag_Character
                      (HTML (User_First - 1))
                    or else HTML (User_First - 1) in '.' | '-')
               loop
                  User_First := User_First - 1;
               end loop;
               while Host_Last < HTML'Last
                 and then Dasyure_String_Helpers.Is_Mention_Host_Character
                   (HTML (Host_Last + 1))
               loop
                  Host_Last := Host_Last + 1;
               end loop;
               if User_First > Pos and then HTML (User_First - 1) = '@' then
                  declare
                     Name : constant String :=
                       "@" & HTML (User_First .. Mark - 1) & "@"
                       & HTML (Mark + Mention_Mark'Length .. Host_Last);
                     Href : constant String := Mention_Href (Name);
                  begin
                     Append (Result, HTML (Pos .. User_First - 2));
                     if Href /= ""
                       and then Ada.Strings.Fixed.Index (Href, """") = 0
                     then
                        Append
                          (Result,
                           "<span class=""h-card""><a href=""" & Href
                           & """ class=""u-url mention"">" & Name
                           & "</a></span>");
                     else
                        Append (Result, Name);
                     end if;
                  end;
               else
                  Append (Result, HTML (Pos .. Mark - 1) & "@");
                  Append (Result, HTML (Mark + Mention_Mark'Length .. Host_Last));
               end if;
               Pos := Host_Last + 1;
            end;
         end;
      end loop;
      if Pos <= HTML'Last then
         Append (Result, HTML (Pos .. HTML'Last));
      end if;
      return To_String (Result);
   end Link_Mentions;

   --  FEP-268d: a post that says who may search it, in any way, is left
   --  to the search to read; an empty list says nothing.
   function Names_Searchers (Object : Dasyure_JSON.Value) return Boolean is
      Value : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Field (Object, "searchableBy");
   begin
      return Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value
        or else Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value
        or else (Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value
                 and then Dasyure_JSON.Length (Value) > 0);
   exception
      when others =>
         return False;
   end Names_Searchers;

   --  The language a post says it is written in: its language -- a code,
   --  or Lemmy's {identifier, name} -- or else the first key of its
   --  contentMap, which is where most remote posts say it; null when it
   --  says none.  Every post that said none read "en", and so did nearly
   --  every remote one.
   function Post_Language (Object : Dasyure_JSON.Value)
     return Dasyure_JSON.Value
   is
      Said  : constant Dasyure_JSON.Value := Field (Object, "language");
      Code  : constant String :=
        (if Kind (Said) = String_Value then String'(Get (Said))
         elsif Kind (Said) = Object_Value then String_Field (Said, "identifier")
         else "");
      Found : Unbounded_String;

      procedure First_Key (Name : String; Data : Dasyure_JSON.Value) is
         pragma Unreferenced (Data);
      begin
         if Length (Found) = 0 and then Name /= "und" then
            Found := To_Unbounded_String (Name);
         end if;
      end First_Key;
   begin
      if Code /= "" and then Code /= "und" then
         return Create (Code);
      end if;
      if Kind (Object_Field (Object, "contentMap")) = Object_Value then
         Iterate (Object_Field (Object, "contentMap"), First_Key'Access);
      end if;
      return (if Length (Found) = 0 then Create_Null
              else Create (To_String (Found)));
   end Post_Language;

   function Build_Base
     (Object   : Dasyure_JSON.Value;
      Account  : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      Result : Dasyure_JSON.Value := Create_Object;
      Published : constant String := String_Field (Object, "published");
      Updated : constant String := String_Field (Object, "updated");
      Name : constant String := String_Field (Object, "name");
      Content_Body : constant String := String_Field (Object, "content");
      --  A post says what it was written in, and a post written in
      --  Markdown reaches a local reader through cmark-gfm, so a table
      --  arrives as a table.  It happens here because here is before
      --  the projection is sealed: the delivery worker receives the
      --  projection under a digest and cannot touch it without the
      --  mutation being read as tampered with.
      --
      --  What leaves for other instances is untouched -- this
      --  projection is the local reader's copy and never federates --
      --  and anything that does not declare itself Markdown is already
      --  HTML and is left alone, because rendering it a second time
      --  would read its own markup as source.
      --
      --  The result is sanitized like any other content.  The renderer
      --  keeps the author's own HTML rather than swallowing it, and the
      --  author of a remote object is a stranger.
      Source_Media : constant String :=
        Ada.Characters.Handling.To_Lower
          (String_Field
             (Object_Field (Object, "source"), "mediaType", "text/html"));
      Source_Text : constant String := String_Field (Object, "sourceContent");
      Rendered_Body : constant String :=
        (if Source_Media /= "text/markdown" or else Source_Text = ""
         then Content_Body
         else Sanitized
           (Link_Mentions
              (Dasyure_Markdown_Render.To_HTML
                 (Protect_Mentions (Source_Text)),
               Object)));
      Content : constant String :=
        (if Name /= "" and then Rendered_Body /= ""
         then Name & "<br><br>" & Rendered_Body
         elsif Name /= "" then Name else Rendered_Body);
      In_Reply : constant String := String_Field (Object, "inReplyTo");
      Tag_Data : constant Dasyure_JSON.Value := Tag_Fields (Object);
   begin
      if Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Object_Value
        or else String_Field (Object, "id") = ""
        or else Dasyure_JSON.Kind (Account) /= Dasyure_JSON.Object_Value
      then
         return Reject
           ("Build_Base",
            (if Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Object_Value
             then "object-not-an-object"
             elsif String_Field (Object, "id") = "" then "object-id-missing"
             else "account-projection-null"),
            String_Field (Object, "id"));
      end if;
      Dasyure_JSON.Set_Field (Result, "uri", String_Field (Object, "id"));
      Dasyure_JSON.Set_Field (Result, "url", String_Field (Object, "id"));
      Dasyure_JSON.Set_Field (Result, "created_at",
         Dasyure_Mastoapi_Classification_Helpers.Masto_Date_From_ISO
           ((if Published'Length >= 19 then Published
             else "1970-01-01T00:00:00Z")));
      Dasyure_JSON.Set_Field (Result, "content", Content);
      Dasyure_JSON.Set_Field (Result, "sensitive", Boolean_Field (Object, "sensitive"));
      Dasyure_JSON.Set_Field (Result, "spoiler_text", String_Field (Object, "summary"));
      Dasyure_JSON.Set_Field (Result, "reblog", Dasyure_JSON.Create_Null);
      Dasyure_JSON.Set_Field (Result, "card", Dasyure_JSON.Create_Null);
      Dasyure_JSON.Set_Field (Result, "language", Post_Language (Object));
      Dasyure_JSON.Set_Field (Result, "filtered", Empty_JSON_Array);
      Dasyure_JSON.Set_Field (Result, "muted", False);
      Dasyure_JSON.Set_Field (Result, "text", String_Field (Object, "sourceContent"));
      --  What that text is written in.  The projection carried the
      --  source and not its type, so delivery had the Markdown in its
      --  hands and no way to know it was Markdown.  Default text/html
      --  for anything that never said: an object from another instance
      --  arrives rendered, and rendering it again would read its markup
      --  as source.
      Dasyure_JSON.Set_Field
        (Result, "text_media_type",
         String_Field
           (Object_Field (Object, "source"), "mediaType", "text/html"));
      if Updated = "" then
         Dasyure_JSON.Set_Field (Result, "edited_at", Dasyure_JSON.Create_Null);
      else
         Dasyure_JSON.Set_Field (Result, "edited_at",
            Dasyure_Mastoapi_Classification_Helpers.Masto_Date_From_ISO
              (Updated));
      end if;
      Set_Runtime_Fields
        (Projection             => Result,
         Account                => Account,
         Media_Attachments      => Media_From_Object (Object),
         Mentions               => Object_Field (Tag_Data, "mentions"),
         Tags                   => Object_Field (Tag_Data, "tags"),
         Emojis                 => Object_Field (Tag_Data, "emojis"),
         Reactions              => Empty_JSON_Array,
         Poll                   => Poll_Fields (Object),
         Status_ID              => Status_ID (Object),
         Visibility             => Visibility (Object),
         In_Reply_To_ID         => In_Reply,
         In_Reply_To_Account_ID => "",
         Favourites_Count       => 0,
         Favourited             => False,
         Reblogs_Count          => 0,
         Reblogged              => False,
         Replies_Count          => 0,
         Dislikes_Count         => 0,
         Disliked               => False,
         Bookmarked             => False,
         Pinned                 => False);
      --  Whether a search by somebody it was not sent to may find it
      --  (FEP-5feb, FEP-268d), as the copy's name will say.  Decided as
      --  it arrives; the search checks the author again when it reads.
      Dasyure_JSON.Set_Field
        (Result, "instance_searchable",
         Boolean_Field (Account, "indexable") or else Names_Searchers (Object));
      return Result;
   exception
      when Error : others =>
         return Reject
           ("Build_Base",
            "exception-" & Ada.Exceptions.Exception_Name (Error),
            String_Field (Object, "id"));
   end Build_Base;

   function Member_Of
     (Projection : Dasyure_JSON.Value;
      Name       : String;
      Handle     : String) return Boolean
   is
      Members : constant Dasyure_JSON.Value := Array_Field (Projection, Name);
   begin
      if Handle = "" then
         return False;
      end if;
      for Index in 1 .. Length (Members) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Members, Index);
         begin
            if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
              and then String'(Dasyure_JSON.Get (Item)) = Handle
            then
               return True;
            end if;
         end;
      end loop;
      return False;
   end Member_Of;

   procedure Overlay_Viewer
     (Projection    : in out Dasyure_JSON.Value;
      Viewer_Handle : String)
   is
   begin
      if Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value then
         return;
      end if;
      Dasyure_Legacy_Fields.Upgrade_Projection (Projection);
      if Dasyure_JSON.Has_Field (Projection, "instance_starred_by") then
         Dasyure_JSON.Set_Field
           (Projection, "favourited",
            Member_Of (Projection, "instance_starred_by", Viewer_Handle));
         Dasyure_JSON.Set_Field
           (Projection, "reblogged",
            Member_Of (Projection, "instance_reblogged_by", Viewer_Handle));
      end if;
      if Dasyure_JSON.Has_Field (Projection, "instance_disliked_by") then
         Dasyure_JSON.Set_Field
           (Projection, "disliked",
            Member_Of (Projection, "instance_disliked_by", Viewer_Handle));
      end if;
      declare
         Names : constant array (1 .. 2) of Unbounded_String :=
           [To_Unbounded_String ("reblog"), To_Unbounded_String ("status")];
      begin
         for Name of Names loop
            declare
               Field_Name : constant String := To_String (Name);
            begin
               if Dasyure_JSON.Has_Field (Projection, Field_Name)
                 and then Dasyure_JSON.Kind
                   (Dasyure_JSON.Field (Projection, Field_Name)) =
                     Dasyure_JSON.Object_Value
               then
                  declare
                     Inner : Dasyure_JSON.Value :=
                       Dasyure_JSON.Field (Projection, Field_Name);
                  begin
                     Overlay_Viewer (Inner, Viewer_Handle);
                     Dasyure_JSON.Set_Field (Projection, Field_Name, Inner);
                  end;
               end if;
            end;
         end loop;
      end;
   end Overlay_Viewer;

   --  A quote shows the quoted post as it is in the store when the
   --  status is built, and is not updated afterwards.  One level: the
   --  quoted post's own quote stays a link in its text.  A post that is
   --  not public or unlisted is not shown inside someone else's, nor is
   --  one whose author has not agreed to it (Dasyure_Quotes).
   function With_Quote
     (Config     : Dasyure_Server_Config.Server_Config;
      Projection : Dasyure_JSON.Value;
      Object     : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      ID     : constant String := Dasyure_Quotes.Quoted_ID (Object);
      Quoted : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Shown  : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      State  : Unbounded_String := To_Unbounded_String ("deleted");
      Quote  : Dasyure_JSON.Value := Create_Object;
      Result : Dasyure_JSON.Value := Projection;
   begin
      if ID = ""
        or else Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value
      then
         return Projection;
      end if;
      if Dasyure_Storage.Get_Object (Config, ID, Quoted)
        and then Dasyure_JSON.Kind (Quoted) = Dasyure_JSON.Object_Value
        and then Actor_ID (Quoted) /= ""
      then
         if Visibility (Quoted) in "public" | "unlisted" then
            declare
               use Dasyure_Quote_Helpers;
               Quote_ID : constant String := String_Field (Object, "id");
               Author   : constant String := Actor_ID (Object);
               Consent  : Quote_State;
            begin
               Dasyure_Quotes.Expect
                 (Config, Quote_ID, ID, Author, Actor_ID (Quoted),
                  String_Field (Object, "quoteAuthorization"));
               Consent := Dasyure_Quotes.Current_State
                 (Config, Quote_ID, ID, Author, Actor_ID (Quoted));
               if Consent /= Accepted then
                  State := To_Unbounded_String (Shown_Name (Consent));
               else
                  Shown := Build_Base
                    (Quoted,
                     Build_Remote_Account (Config, Actor_ID (Quoted)));
                  if Dasyure_JSON.Kind (Shown) = Dasyure_JSON.Object_Value
                  then
                     State := To_Unbounded_String ("accepted");
                  end if;
               end if;
            end;
         else
            State := To_Unbounded_String ("unauthorized");
         end if;
      end if;
      Dasyure_JSON.Set_Field (Quote, "state", To_String (State));
      Dasyure_JSON.Set_Field
        (Quote, "quoted_status",
         (if To_String (State) = "accepted" then Shown
          else Dasyure_JSON.Create_Null));
      Dasyure_JSON.Set_Field (Result, "quote", Quote);
      return Result;
   end With_Quote;

   --  A quoted post whose author the reader blocked, or whose instance
   --  is blocked, is not shown inside the quote: Mastodon's two states
   --  for it, so a client says why.
   function Without_Blocked_Quote
     (Config     : Dasyure_Server_Config.Server_Config;
      Reader     : Dasyure_Storage.User;
      Projection : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      Quote  : Dasyure_JSON.Value :=
        Object_Field (Projection, "quote");
      Author : constant String :=
        String_Field
          (Object_Field
             (Object_Field (Quote, "quoted_status"),
              "account"),
           "uri");
      State  : constant String :=
        (if Author = "" then ""
         elsif To_String (Reader.UID) /= ""
           and then Dasyure_Storage.Is_Blocked (Reader, Author)
         then "blocked_account"
         elsif Dasyure_Storage.Is_Instance_Manually_Blocked (Config, Author)
           or else Dasyure_Storage.Is_Instance_Automatically_Blocked
                     (Config, Author)
         then "blocked_domain"
         else "");
      Result : Dasyure_JSON.Value := Projection;
   begin
      if State = "" then
         return Projection;
      end if;
      Dasyure_JSON.Set_Field (Quote, "state", State);
      Dasyure_JSON.Set_Field
        (Quote, "quoted_status", Dasyure_JSON.Create_Null);
      Dasyure_JSON.Set_Field (Result, "quote", Quote);
      return Result;
   end Without_Blocked_Quote;

   procedure Refresh_Quote
     (Config     : Dasyure_Server_Config.Server_Config;
      Reader     : Dasyure_Storage.User;
      Projection : in out Dasyure_JSON.Value;
      Changes    : in out Unbounded_String)
   is
      use Dasyure_Quote_Helpers;
      ID    : constant String := String_Field (Projection, "uri");
      Quote : Dasyure_JSON.Value := Object_Field (Projection, "quote");
      Shown : constant String := String_Field (Quote, "state");
      Item  : Dasyure_Quotes.Quote_Record;

      procedure Inside (Name : String) is
         Inner : Dasyure_JSON.Value := Object_Field (Projection, Name);
      begin
         if Dasyure_JSON.Kind (Inner) = Dasyure_JSON.Object_Value then
            Refresh_Quote (Config, Reader, Inner, Changes);
            Dasyure_JSON.Set_Field (Projection, Name, Inner);
         end if;
      end Inside;
   begin
      if Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value then
         return;
      end if;
      Inside ("reblog");
      Inside ("status");
      --  The other states say something else than the author's consent.
      if ID = ""
        or else Shown not in "pending" | "accepted" | "rejected" | "revoked"
        or else not Dasyure_Quotes.Find (Config, ID, Item)
        or else Shown = Shown_Name (Item.State)
      then
         return;
      end if;
      if Item.State = Accepted then
         declare
            Object : Dasyure_JSON.Value;
         begin
            if not Dasyure_Storage.Get_Object (Config, ID, Object) then
               return;
            end if;
            Projection := Without_Blocked_Quote
              (Config, Reader, With_Quote (Config, Projection, Object));
         end;
      else
         Dasyure_JSON.Set_Field (Quote, "state", Shown_Name (Item.State));
         Dasyure_JSON.Set_Field
           (Quote, "quoted_status", Dasyure_JSON.Create_Null);
         Dasyure_JSON.Set_Field (Projection, "quote", Quote);
      end if;
      Append
        (Changes,
         ID & " "
         & String_Field (Object_Field (Projection, "quote"), "state") & ";");
   end Refresh_Quote;

   --  The account a reply answers, as Mastodon gives it: the id of the
   --  parent's author, when the parent is stored here.  Unknown, it
   --  stays null.  Worked out once, when the post is projected.
   function With_Reply_Account
     (Config     : Dasyure_Server_Config.Server_Config;
      Projection : Dasyure_JSON.Value;
      Object     : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      Result : Dasyure_JSON.Value := Projection;
      Parent : Dasyure_JSON.Value;
      Reply  : constant String := String_Field (Object, "inReplyTo");
   begin
      if Reply /= ""
        and then Dasyure_JSON.Kind (Result) = Dasyure_JSON.Object_Value
        and then String_Field (Result, "in_reply_to_account_id") = ""
        and then Dasyure_Storage.Get_Object (Config, Reply, Parent)
        and then Actor_ID (Parent) /= ""
      then
         Dasyure_JSON.Set_Field
           (Result, "in_reply_to_account_id",
            GNAT.MD5.Digest (Actor_ID (Parent)));
      end if;
      return Result;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "status.projection",
            Event   => "reply-account-unknown",
            Reason  => "exception",
            File    => "src/storage/dasyure_status_projection.adb",
            Line    => 1,
            Site    => "xulf-7a3f1c58-9e2d-4b06-8c47-5d1e9b2a6f80",
            Extra   =>
              Dasyure_Log.Field ("in-reply-to", Reply)
              & Dasyure_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "in-reply-to,exception,retry");
         return Projection;
   end With_Reply_Account;

   function Build_Local
     (Config   : Dasyure_Server_Config.Server_Config;
      User     : Dasyure_Storage.User;
      Object   : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
   begin
      return With_Reply_Account
        (Config,
         With_Quote
           (Config, Build_Base (Object, Account_From_User (Config, User)),
            Object),
         Object);
   end Build_Local;

   function Build_Local_Reblog
     (Config   : Dasyure_Server_Config.Server_Config;
      User     : Dasyure_Storage.User;
      Announce : Dasyure_JSON.Value;
      Target   : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      Result : Dasyure_JSON.Value := Build_Local (Config, User, Announce);
      Reblog : constant Dasyure_JSON.Value := Build_Remote (Config, Target);
   begin
      if Dasyure_JSON.Kind (Result) /= Dasyure_JSON.Object_Value
        or else Dasyure_JSON.Kind (Reblog) /= Dasyure_JSON.Object_Value
      then
         return Reject
           ("Build_Local_Reblog",
            (if Dasyure_JSON.Kind (Result) /= Dasyure_JSON.Object_Value
             then "announce-projection-null"
             else "reblogged-target-projection-null"),
            String_Field (Announce, "id"));
      end if;
      Dasyure_JSON.Set_Field (Result, "reblog", Reblog);
      return Result;
   exception
      when Error : others =>
         return Reject
           ("Build_Local_Reblog",
            "exception-" & Ada.Exceptions.Exception_Name (Error),
            String_Field (Announce, "id"));
   end Build_Local_Reblog;

   function Build_Remote_Reblog
     (Config    : Dasyure_Server_Config.Server_Config;
      Announce  : Dasyure_JSON.Value;
      Reblogged : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      Result : Dasyure_JSON.Value := Build_Remote (Config, Announce);
   begin
      if Dasyure_JSON.Kind (Result) /= Dasyure_JSON.Object_Value
        or else Dasyure_JSON.Kind (Reblogged)
                  /= Dasyure_JSON.Object_Value
      then
         return Reject
           ("Build_Remote_Reblog",
            (if Dasyure_JSON.Kind (Result) /= Dasyure_JSON.Object_Value
             then "announce-projection-null"
             else "reblogged-projection-null"),
            String_Field (Announce, "id"));
      end if;
      Dasyure_JSON.Set_Field (Result, "reblog", Reblogged);
      return Result;
   exception
      when Error : others =>
         return Reject
           ("Build_Remote_Reblog",
            "exception-" & Ada.Exceptions.Exception_Name (Error),
            String_Field (Announce, "id"));
   end Build_Remote_Reblog;

   function Build_Remote
     (Config   : Dasyure_Server_Config.Server_Config;
      Object   : Dasyure_JSON.Value) return Dasyure_JSON.Value
   is
      ID : constant String := Actor_ID (Object);
   begin
      if ID = "" then
         return Reject
           ("Build_Remote", "object-actor-missing",
            String_Field (Object, "id"));
      end if;
      return With_Reply_Account
        (Config,
         With_Quote
           (Config, Build_Base (Object, Build_Remote_Account (Config, ID)),
            Object),
         Object);
   exception
      when Error : others =>
         return Reject
           ("Build_Remote",
            "exception-" & Ada.Exceptions.Exception_Name (Error),
            String_Field (Object, "id"));
   end Build_Remote;

   function Build_Remote_Account
     (Config   : Dasyure_Server_Config.Server_Config;
      Actor_ID : String) return Dasyure_JSON.Value
   is
      Actor : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Slash : Natural := 0;
   begin
      if Actor_ID = "" then
         return Reject ("Build_Remote_Account", "actor-id-missing");
      end if;
      if not Dasyure_Storage.Get_Object (Config, Actor_ID, Actor) then
         Actor := Create_Object;
         Slash := Ada.Strings.Fixed.Index
           (Actor_ID, "/", Going => Ada.Strings.Backward);
         Dasyure_JSON.Set_Field (Actor, "id", Actor_ID);
         Dasyure_JSON.Set_Field (Actor, "preferredUsername",
            (if Slash = 0 or else Slash = Actor_ID'Last then "remote"
             else Actor_ID (Slash + 1 .. Actor_ID'Last)));
         Actor := Dasyure_JSON.With_Field (Actor, "type", Dasyure_JSON.Create ("Person"));
      end if;
      return Account_From_Actor (Actor);
   exception
      when Error : others =>
         return Reject
           ("Build_Remote_Account",
            "exception-" & Ada.Exceptions.Exception_Name (Error), Actor_ID);
   end Build_Remote_Account;

   function Revision (Projection : Dasyure_JSON.Value) return String is
      Text : constant String := Write (Projection);
      Digest : constant GNAT.SHA256.Message_Digest := GNAT.SHA256.Digest (Text);
   begin
      return String (Digest);
   end Revision;
end Dasyure_Status_Projection;
