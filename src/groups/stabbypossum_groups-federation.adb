with Ada.Exceptions;

with Native_JSON_Values;
with Stabbypossum_Groups.Federation_Helpers;

package body Stabbypossum_Groups.Federation is
   use Ada.Strings.Unbounded;
   use Native_JSON_Values;
   use type Stabbypossum_Groups.Federation_Helpers.Embedded_Envelope_Kind;
   use type Stabbypossum_Groups.Federation_Helpers.Embedded_Decision;
   use type Stabbypossum_Groups.Port.Fetch_Result;

   package Helpers renames Stabbypossum_Groups.Federation_Helpers;

   Here : constant String := "src/groups/stabbypossum_groups-federation.adb";

   function String_Field
     (Object  : Value;
      Name    : String;
      Default : String := "") return String
   is
     (if Kind (Object) = Object_Value
        and then Has_Field (Object, Name)
        and then Kind (Field (Object, Name)) = String_Value
      then As_String (Field (Object, Name))
      else Default);

   function Object_Field (Object : Value; Name : String) return Value is
     (if Kind (Object) = Object_Value and then Has_Field (Object, Name)
      then Field (Object, Name) else Create_Null);

   function Followed_Groups
     (Port : Stabbypossum_Groups.Port.Instance'Class) return Value
   is
      Confirmed : constant Value := Port.Following;
      Result    : Value := Create_Array;
      Candidate_Count : Natural := 0;
      Group_Count     : Natural := 0;
      Invalid_Count   : Natural := 0;
   begin
      for Index in 1 .. Length (Confirmed) loop
         declare
            Item : constant Value := Element (Confirmed, Index);
         begin
            if Kind (Item) = String_Value then
               declare
                  Actor        : constant String := As_String (Item);
                  Actor_Object : Value;
                  Cache_OK     : constant Boolean :=
                    Port.Followed_Actor (Actor, Actor_Object);
                  Include      : constant Boolean :=
                    Helpers
                      .Include_In_Followed_Groups
                        (Follow_Is_Confirmed => True,
                         Cache_Is_Object     => Cache_OK,
                         Actor_ID_Matches    =>
                           Cache_OK
                           and then String_Field (Actor_Object, "id") = Actor,
                         Actor_Is_Group      =>
                           Cache_OK
                           and then
                             String_Field (Actor_Object, "type") = "Group");
               begin
                  Candidate_Count := Candidate_Count + 1;
                  if Include then
                     Result := With_Element (Result, Actor_Object);
                     Group_Count := Group_Count + 1;
                  elsif not Cache_OK then
                     Invalid_Count := Invalid_Count + 1;
                  end if;
               end;
            else
               Invalid_Count := Invalid_Count + 1;
            end if;
         end;
      end loop;

      Port.Log
        (Stabbypossum_Groups.Port.Debug,
         Context => "group.following-list",
         Event   => "listed",
         Reason  => "confirmed-group-cache-enumerated",
         File    => Here,
         Line    => 1,
         Site    => "xulf-b318696c-ad08-4fd2-8611-85010bb88a67",
         Extra   =>
           Port.Field
             ("uid", Port.Reader_UID)
           & Port.Field
             ("candidate-count", Integer (Candidate_Count))
           & Port.Field ("group-count", Integer (Group_Count))
           & Port.Field ("invalid-count", Integer (Invalid_Count))
           & Port.Field ("network-fetch", "false")
           & Port.Field ("retry", "false"),
         Required_Fields =>
           "uid,candidate-count,group-count,invalid-count,network-fetch,retry");

      return Result;
   exception
      when Error : others =>
         Port.Log
           (Stabbypossum_Groups.Port.Error,
            Context => "group.following-list",
            Event   => "list-failed",
            Reason  => "confirmed-group-cache-exception",
            File    => Here,
            Line    => 1,
            Site    => "xulf-78f88ee9-29f1-4ac2-8ac3-05665f55c25f",
            Extra   =>
              Port.Field
                ("uid", Port.Reader_UID)
              & Port.Field
                ("candidate-count", Integer (Candidate_Count))
              & Port.Field ("group-count", Integer (Group_Count))
              & Port.Field ("invalid-count", Integer (Invalid_Count))
              & Port.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Port.Field ("network-fetch", "false")
              & Port.Field ("retry", "false"),
            Required_Fields =>
              "uid,candidate-count,group-count,invalid-count,exception,"
              & "network-fetch,retry");
         return Result;
   end Followed_Groups;

   function Object_ID (Item : Value) return String is
   begin
      if Kind (Item) = String_Value then
         return As_String (Item);
      elsif Kind (Item) = Object_Value then
         return String_Field (Item, "id");
      end if;

      return "";
   end Object_ID;

   function Object_Type (Item : Value) return String is
   begin
      if Kind (Item) = Object_Value then
         return String_Field (Item, "type", "(null)");
      end if;

      return "(null)";
   end Object_Type;

   function Attributed_To (Object : Value) return String is
   begin
      if Kind (Object) /= Object_Value then
         return "";
      end if;

      declare
         Actor : constant Value := Object_Field (Object, "attributedTo");
      begin
         if Kind (Actor) = String_Value then
            return As_String (Actor);
         elsif Kind (Actor) = Object_Value then
            return String_Field (Actor, "id");
         elsif Kind (Actor) = Array_Value then
            declare
               Items : constant Value := Actor;
            begin
               for Index in 1 .. Length (Items) loop
                  declare
                     Item : constant Value := Element (Items, Index);
                  begin
                     if Kind (Item) = Object_Value
                       and then String_Field (Item, "type") = "Person"
                       and then String_Field (Item, "id") /= ""
                     then
                        return String_Field (Item, "id");
                     end if;
                  end;
               end loop;
            end;
         end if;
      end;

      return String_Field (Object, "actor");
   end Attributed_To;

   function Value_Contains
     (Item   : Value;
      Needle : String) return Boolean
   is
   begin
      if Kind (Item) = String_Value then
         return As_String (Item) = Needle;
      elsif Kind (Item) = Array_Value then
         declare
            Items : constant Value := Item;
         begin
            for Index in 1 .. Length (Items) loop
               if Value_Contains (Element (Items, Index), Needle) then
                  return True;
               end if;
            end loop;
         end;
      end if;

      return False;
   end Value_Contains;

   --  Whatever a group may carry.  It was Note, Page and Article, and a
   --  community's poll or video was not group content.
   function Supported_Content_Type (Name : String) return Boolean is
     (Name = "Note" or else Name = "Page" or else Name = "Article"
      or else Name = "Question" or else Name = "Video"
      or else Name = "Audio" or else Name = "Event");

   function Is_Validated_Transport
     (Port         : Stabbypossum_Groups.Port.Instance'Class;
      Announcer    : String;
      Group_Object : Value;
      Envelope     : Value) return Boolean
   is
      Envelope_Type : constant String := Object_Type (Envelope);
      Envelope_Kind :
        Helpers.Embedded_Envelope_Kind :=
          Helpers.Unsupported_Envelope;
      Content : Value := Create_Null;
   begin
      if Kind (Envelope) /= Object_Value then
         return False;
      elsif Envelope_Type = "Create"
        and then Kind (Object_Field (Envelope, "object")) = Object_Value
      then
         Envelope_Kind := Helpers.Create_Envelope;
         Content := Object_Field (Envelope, "object");
      elsif Supported_Content_Type (Envelope_Type) then
         Envelope_Kind :=
           Helpers.Direct_Object_Envelope;
         Content := Envelope;
      else
         return False;
      end if;

      return Helpers.Decide_Embedded_Group_Content
        (Envelope              => Envelope_Kind,
         Announcer_Is_Group    =>
           String_Field (Group_Object, "id") = Announcer
           and then String_Field (Group_Object, "type") = "Group",
         Announcer_Is_Followed => Port.Is_Following (Announcer),
         Content_Type_OK       =>
           Supported_Content_Type (Object_Type (Content)),
         Content_ID_OK         => Port.Safe_URI (Object_ID (Content)),
         Same_Host_As_Group    =>
           Port.Same_Host (Object_ID (Content), Announcer))
        /= Helpers.Not_Group_Content;
   exception
      when others =>
         return False;
   end Is_Validated_Transport;

   --  The community a post says it belongs to: its audience, when that
   --  names a Group the post is also addressed to.  Lemmy and NodeBB set
   --  both on posts and on comments, so a reply reaches the community
   --  whether or not the reader follows it.
   function Declared_Community
     (Port   : Stabbypossum_Groups.Port.Instance'Class;
      Parent : Value) return String
   is
      Audience_Field : constant Value := Object_Field (Parent, "audience");
      Audience : constant String :=
        (if Kind (Audience_Field) = String_Value
         then As_String (Audience_Field)
         elsif Kind (Audience_Field) = Array_Value
           and then Length (Audience_Field) = 1
           and then Kind (Element (Audience_Field, 1)) = String_Value
         then As_String (Element (Audience_Field, 1))
         else "");
      Actor : Value;
      Status : Integer := 0;
      Fetch : Stabbypossum_Groups.Port.Fetch_Result :=
        Stabbypossum_Groups.Port.Unreachable;
   begin
      if Audience = "" or else not Port.Safe_URI (Audience) then
         return "";
      end if;
      if Port.Stored_Object (Audience, Actor) then
         Fetch := Stabbypossum_Groups.Port.Fetched;
      else
         Port.Fetch_Actor (Audience, Actor, Status, Fetch);
      end if;
      declare
         Is_Group : constant Boolean :=
           Fetch = Stabbypossum_Groups.Port.Fetched
           and then String_Field (Actor, "id") = Audience
           and then String_Field (Actor, "type") = "Group";
         Addressed : constant Boolean :=
           Value_Contains (Object_Field (Parent, "to"), Audience)
           or else Value_Contains (Object_Field (Parent, "cc"), Audience);
         Include : constant Boolean :=
           Helpers.Include_Declared_Community
             (Audience_Is_Safe   => True,
              Audience_Is_Group  => Is_Group,
              Group_Is_Addressed => Addressed);
      begin
         Port.Log
           (Stabbypossum_Groups.Port.Debug,
            Context => "group.reply-routing",
            Event   => "declared-community",
            Reason  =>
              (if Include then "parent-audience-is-group"
               elsif Fetch /= Stabbypossum_Groups.Port.Fetched
               then "audience-actor-unavailable"
               elsif not Is_Group then "audience-not-group"
               else "group-not-addressed"),
            File    => Here,
            Line    => 1,
            Site    => "xulf-3e7a9c51-0b2d-4f86-9a14-c6d8e2f07b39",
            Extra   =>
              Port.Field ("uid", Port.Reader_UID)
              & Port.Field ("audience", Audience)
              & Port.Field ("fetch-status", Status)
              & Port.Field ("selected", (if Include then "true" else "false"))
              & Port.Field ("retry", "false"),
            Required_Fields => "uid,audience,fetch-status,selected,retry");
         return (if Include then Audience else "");
      end;
   exception
      when others =>
         return "";
   end Declared_Community;

   --  A Mastodon post in a community names no audience: the community is
   --  only in its to or cc.  A followed Group found there takes the reply,
   --  or the community never hears of it and never relays it.
   function Addressed_Followed_Group
     (Port   : Stabbypossum_Groups.Port.Instance'Class;
      Parent : Value) return String
   is
      function First_In (List : Value) return String is
      begin
         if Kind (List) = String_Value then
            declare
               Candidate : constant String := As_String (List);
               Actor     : Value;
            begin
               if Port.Is_Following (Candidate)
                 and then Port.Stored_Object (Candidate, Actor)
                 and then String_Field (Actor, "id") = Candidate
                 and then String_Field (Actor, "type") = "Group"
               then
                  return Candidate;
               end if;
            end;
         elsif Kind (List) = Array_Value then
            for Index in 1 .. Length (List) loop
               declare
                  Found : constant String := First_In (Element (List, Index));
               begin
                  if Found /= "" then
                     return Found;
                  end if;
               end;
            end loop;
         end if;
         return "";
      end First_In;

      To_Group : constant String := First_In (Object_Field (Parent, "to"));
      Found    : constant String :=
        (if To_Group /= "" then To_Group
         else First_In (Object_Field (Parent, "cc")));
   begin
      Port.Log
        (Stabbypossum_Groups.Port.Debug,
         Context => "group.reply-routing",
         Event   => "addressed-group",
         Reason  =>
           (if Found /= "" then "parent-addressed-to-followed-group"
            else "no-followed-group-addressed"),
         File    => Here,
         Line    => 1,
         Site    => "xulf-8c41e7a2-5d93-4b60-a1f8-3e27c9b05d14",
         Extra   =>
           Port.Field ("uid", Port.Reader_UID)
           & Port.Field ("parent-id", Object_ID (Parent))
           & Port.Field ("group-actor", (if Found = "" then "n/a" else Found))
           & Port.Field ("retry", "false"),
         Required_Fields => "uid,parent-id,group-actor,retry");
      return Found;
   exception
      when others =>
         return "";
   end Addressed_Followed_Group;

   function Reply_Audience
     (Port   : Stabbypossum_Groups.Port.Instance'Class;
      Parent : Value) return String
   is
      Parent_ID : constant String := Object_ID (Parent);
      Announces : constant Value := Port.Announcers (Parent_ID);
   begin
      if Parent_ID = "" or else Kind (Announces) /= Array_Value then
         return Declared_Community (Port, Parent);
      end if;

      declare
         Items : constant Value := Announces;
      begin
         for Index in 1 .. Length (Items) loop
            declare
               Item : constant Value := Element (Items, Index);
            begin
               if Kind (Item) = String_Value then
                  declare
                     Candidate : constant String := As_String (Item);
                     Actor_Object : Value;
                     Actor_Found : constant Boolean :=
                       Port.Stored_Object (Candidate, Actor_Object);
                     Is_Group : constant Boolean :=
                       Actor_Found
                       and then String_Field (Actor_Object, "id") = Candidate
                       and then String_Field (Actor_Object, "type") = "Group";
                     Is_Followed : constant Boolean :=
                       Port.Is_Following (Candidate);
                     Audience_Matches : constant Boolean :=
                       Value_Contains
                         (Object_Field (Parent, "audience"), Candidate);
                     Group_Addressed : constant Boolean :=
                       Value_Contains (Object_Field (Parent, "to"), Candidate)
                       or else Value_Contains
                         (Object_Field (Parent, "cc"), Candidate);
                     Include : constant Boolean :=
                       Helpers
                         .Include_Group_In_Reply
                           (Audience_Matches      => Audience_Matches,
                            Group_Is_Addressed    => Group_Addressed,
                            Announced_By_Group    => True,
                            Announcer_Is_Group    => Is_Group,
                            Announcer_Is_Followed => Is_Followed);
                  begin
                     Port.Log
                       (Stabbypossum_Groups.Port.Debug,
                        Context => "group.reply-routing",
                        Event   => "decision",
                        Reason  =>
                          (if Include then "verified-group-audience"
                           elsif not Actor_Found then "announcer-not-cached"
                           elsif not Is_Group then "announcer-not-group"
                           elsif not Is_Followed then "group-not-followed"
                           elsif not Audience_Matches then
                             "group-not-in-audience"
                           else "group-not-addressed"),
                        File    =>
                          Here,
                        Line    => 177,
                        Site    =>
                          "xulf-d63912c3-a146-4f9a-a685-8b666a608a5e",
                        Extra   =>
                          Port.Field ("action", "route-reply")
                          & Port.Field
                              ("uid", Port.Reader_UID)
                          & Port.Field ("parent-id", Parent_ID)
                          & Port.Field ("group-actor", Candidate)
                          & Port.Field
                              ("actor-found",
                               (if Actor_Found then "true" else "false"))
                          & Port.Field
                              ("actor-is-group",
                               (if Is_Group then "true" else "false"))
                          & Port.Field
                              ("actor-followed",
                               (if Is_Followed then "true" else "false"))
                          & Port.Field
                              ("audience-matches",
                               (if Audience_Matches
                                then "true" else "false"))
                          & Port.Field
                              ("group-addressed",
                               (if Group_Addressed
                                then "true" else "false"))
                          & Port.Field
                              ("selected",
                               (if Include then "true" else "false"))
                          & Port.Field ("retry", "false"),
                        Required_Fields =>
                          "action,uid,parent-id,group-actor,actor-found,"
                          & "actor-is-group,actor-followed,audience-matches,"
                          & "group-addressed,selected,retry");

                     if Include then
                        return Candidate;
                     end if;
                  end;
               end if;
            end;
         end loop;
      end;

      declare
         Declared : constant String := Declared_Community (Port, Parent);
      begin
         if Declared /= "" then
            return Declared;
         end if;
      end;

      return Addressed_Followed_Group (Port, Parent);
   end Reply_Audience;

   procedure Resolve_Embedded_Announce
     (Port         : Stabbypossum_Groups.Port.Instance'Class;
      Announcer    : String;
      Envelope     : Value;
      Content      : out Value;
      Canonical_ID : out Unbounded_String;
      Result       : out Embedded_Group_Result)
   is
      Envelope_Type : constant String := Object_Type (Envelope);
      Envelope_Kind :
        Helpers.Embedded_Envelope_Kind :=
          Helpers.Unsupported_Envelope;
      Group_Object : Value;
      Group_Status : Integer := 0;
      Group_Fetch  : Stabbypossum_Groups.Port.Fetch_Result;
   begin
      Content := Create_Null;
      Canonical_ID := Null_Unbounded_String;
      Result := Embedded_Not_Applicable;

      if Kind (Envelope) /= Object_Value then
         return;
      elsif Envelope_Type = "Create"
        and then Kind (Object_Field (Envelope, "object")) = Object_Value
      then
         Envelope_Kind :=
           Helpers.Create_Envelope;
         Content := Object_Field (Envelope, "object");
      elsif Supported_Content_Type (Envelope_Type) then
         Envelope_Kind :=
           Helpers.Direct_Object_Envelope;
         Content := Envelope;
      else
         return;
      end if;

      if not Port.Is_Following (Announcer) then
         return;
      end if;

      if not Port.Stored_Object (Announcer, Group_Object) then
         Port.Fetch_Actor
           (Announcer, Group_Object, Group_Status, Group_Fetch);
         if Group_Fetch /= Stabbypossum_Groups.Port.Fetched then
            Result := Embedded_Store_Failed;
            Port.Log
              (Stabbypossum_Groups.Port.Debug,
               Context => "group.announce",
               Event   => "defer",
               Reason  => "group-actor-unavailable",
               File    =>
                 Here,
               Line    => 282,
               Site    => "xulf-e08f34a8-d658-4098-bf85-6aa5fafde7c2",
               Extra   =>
                 Port.Field ("action", "resolve-embedded-content")
                 & Port.Field ("uid", Port.Reader_UID)
                 & Port.Field ("group-actor", Announcer)
                 & Port.Field ("envelope-type", Envelope_Type)
                 & Port.Field ("actor-status", Group_Status)
                 & Port.Field ("retry", "true"),
               Required_Fields =>
                 "action,uid,group-actor,envelope-type,actor-status,retry");
            return;
         end if;
      end if;

      declare
         Content_ID : constant String := Object_ID (Content);
         Content_Type : constant String := Object_Type (Content);
         Announcer_Is_Group : constant Boolean :=
           String_Field (Group_Object, "id") = Announcer
           and then String_Field (Group_Object, "type") = "Group";
         Content_Type_OK : constant Boolean :=
           Supported_Content_Type (Content_Type);
         Content_ID_OK : constant Boolean := Port.Safe_URI (Content_ID);
         Same_Host : constant Boolean :=
           Port.Same_Host (Content_ID, Announcer);
         Decision : constant Helpers.Embedded_Decision :=
           Helpers.Decide_Embedded_Group_Content
             (Envelope              => Envelope_Kind,
              Announcer_Is_Group    => Announcer_Is_Group,
              Announcer_Is_Followed => True,
              Content_Type_OK       => Content_Type_OK,
              Content_ID_OK         => Content_ID_OK,
              Same_Host_As_Group    => Same_Host);
      begin
         Port.Log
           ((if Decision = Helpers.Take_Embedded
             then Stabbypossum_Groups.Port.Debug
             else Stabbypossum_Groups.Port.Info),
            Context => "group.announce",
            Event   => "decision",
            Reason  =>
              (case Decision is
                 when Helpers.Take_Embedded => "content-of-the-group-host",
                 when Helpers.Fetch_From_Origin => "content-fetched-from-origin",
                 when Helpers.Not_Group_Content =>
                   (if not Announcer_Is_Group then "announcer-not-group"
                    elsif not Content_Type_OK then "unsupported-content-type"
                    else "unsafe-content-id")),
            File    => Here,
            Line    => 1,
            Site    => "xulf-e9a612ac-fad6-4610-a627-2b5db5a09f51",
            Extra   =>
              Port.Field ("action", "resolve-embedded-content")
              & Port.Field ("uid", Port.Reader_UID)
              & Port.Field ("group-actor", Announcer)
              & Port.Field ("envelope-type", Envelope_Type)
              & Port.Field ("object-id", Content_ID)
              & Port.Field ("object-type", Content_Type)
              & Port.Field ("retry", "false"),
            Required_Fields =>
              "action,uid,group-actor,envelope-type,object-id,object-type,"
              & "retry");

         case Decision is
            when Helpers.Take_Embedded =>
               Canonical_ID := To_Unbounded_String (Content_ID);
               Result := Embedded_Validated;
            when Helpers.Fetch_From_Origin =>
               Canonical_ID := To_Unbounded_String (Content_ID);
               Content := Create_Null;
               Result := Embedded_Fetch_Origin;
            when Helpers.Not_Group_Content =>
               --  Not a group's: the Announce is read as any other, by
               --  fetching what it names.
               Content := Create_Null;
               Result := Embedded_Not_Applicable;
         end case;
      end;
   exception
      when Error : others =>
         Port.Log
           (Stabbypossum_Groups.Port.Error,
            Context => "group.announce",
            Event   => "resolve-failed",
            Reason  => "embedded-group-content-exception",
            File    => Here,
            Line    => 432,
            Extra   =>
              Port.Field ("action", "resolve-embedded-content")
              & Port.Field ("uid", Port.Reader_UID)
              & Port.Field ("group-actor", Announcer)
              & Port.Field
                  ("exception", Ada.Exceptions.Exception_Name (Error))
              & Port.Field ("retry", "true"));
         Content := Create_Null;
         Canonical_ID := Null_Unbounded_String;
         Result := Embedded_Store_Failed;
   end Resolve_Embedded_Announce;
   function Community_Of
     (Port      : Stabbypossum_Groups.Port.Instance'Class;
      Object    : Value;
      Announcer : String := "") return String
   is
      function Is_Group (ID : String) return Boolean is
         Actor : Value;
      begin
         return ID /= ""
           and then Port.Stored_Object (ID, Actor)
           and then String_Field (Actor, "id") = ID
           and then String_Field (Actor, "type") = "Group";
      end Is_Group;

      Audience_Field : constant Value := Object_Field (Object, "audience");
      Audience : constant String :=
        (if Kind (Audience_Field) = String_Value
         then As_String (Audience_Field)
         elsif Kind (Audience_Field) = Array_Value
           and then Length (Audience_Field) = 1
           and then Kind (Element (Audience_Field, 1)) = String_Value
         then As_String (Element (Audience_Field, 1))
         else "");
   begin
      if Is_Group (Announcer) then
         return Announcer;
      elsif Is_Group (Audience) then
         return Audience;
      end if;
      return "";
   exception
      when others =>
         return "";
   end Community_Of;

   function Communities_Of
     (Port         : Stabbypossum_Groups.Port.Instance'Class;
      Object       : Value;
      Announcer    : String := "";
      Only_Relayed : Boolean := False) return Value
   is
      Most   : constant := 3;
      Found  : Value := Create_Array;
      Author : constant String := String_Field (Object, "attributedTo");

      procedure Consider (ID : String) is
         Actor : Value;
      begin
         if Length (Found) >= Most or else ID = "" or else ID = Author then
            return;
         end if;
         for Index in 1 .. Length (Found) loop
            if As_String (Element (Found, Index)) = ID then
               return;
            end if;
         end loop;
         if Port.Is_Following (ID)
           and then Port.Stored_Object (ID, Actor)
           and then String_Field (Actor, "id") = ID
           and then String_Field (Actor, "type") = "Group"
         then
            Found := With_Element (Found, Create (ID));
         end if;
      end Consider;

      --  A field holding an id, or an array of ids or of objects with one
      --  (a Mention's "href").
      procedure Consider_All (List : Value; Key : String) is
      begin
         if Kind (List) = String_Value then
            Consider (As_String (List));
         elsif Kind (List) = Array_Value then
            for Index in 1 .. Length (List) loop
               declare
                  Item : constant Value := Element (List, Index);
               begin
                  if Kind (Item) = String_Value then
                     Consider (As_String (Item));
                  elsif Key /= "" and then Kind (Item) = Object_Value
                    and then String_Field (Item, "type") = "Mention"
                  then
                     Consider (String_Field (Item, Key));
                  end if;
               end;
            end loop;
         end if;
      end Consider_All;
   begin
      --  Nobody reads the federated timeline, and nobody follows a thing.
      if Port.Reader_UID = "" then
         return Found;
      end if;
      Consider (Announcer);
      if Only_Relayed then
         return Found;
      end if;
      Consider_All (Object_Field (Object, "audience"), "");
      Consider_All (Object_Field (Object, "to"), "");
      Consider_All (Object_Field (Object, "cc"), "");
      Consider_All (Object_Field (Object, "tag"), "href");
      return Found;
   exception
      when others =>
         return Create_Array;
   end Communities_Of;
end Stabbypossum_Groups.Federation;
