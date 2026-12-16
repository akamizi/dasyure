with Ada.Calendar;
with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Strings.Unbounded;

with Dasyure_JSON;

with Dasyure_FS;
with Dasyure_Log;
with Dasyure_S2S_HTTP;
with Dasyure_String_Helpers;
with Dasyure_URL_Helpers;
with Dasyure_Version;

package body Dasyure_Queue_Webmention is

   --  A form sends its lines ending in CR LF: the CR is as blank as
   --  a space, or it ends up at the end of a link.
   Line_Blanks : constant Ada.Strings.Maps.Character_Set :=
     Ada.Strings.Maps.To_Set (" " & ASCII.HT & ASCII.CR);
   use Ada.Strings.Unbounded;
   use Dasyure_String_Helpers;
   use type Ada.Calendar.Time;
   use type Dasyure_JSON.Value_Kind;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   function Read_File (Path : String) return String is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Dasyure_FS.Read_Text_File_Under (Root, Path);
   end Read_File;

   function String_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : String := "") return String
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (Object, Name)
        and then Dasyure_JSON.Kind (Dasyure_JSON.Get (Object, Name))
          = Dasyure_JSON.String_Value
      then
         return Dasyure_JSON.Get (Object, Name);
      end if;

      return Default;
   end String_Field;

   function Object_Field
     (Object : Dasyure_JSON.Value;
      Name   : String) return Dasyure_JSON.Value
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value and then Dasyure_JSON.Has_Field
        (Object, Name)
      then
         return Dasyure_JSON.Get (Object, Name);
      end if;

      return Dasyure_JSON.Create_Null;
   end Object_Field;

   function User_Config
     (User : Dasyure_Storage.User) return Dasyure_JSON.Value;

   function Unix_Now return Integer is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
   begin
      return Integer (Ada.Calendar.Clock - Epoch);
   end Unix_Now;

   function HTML_Lower (Value : String) return String is
   begin
      return Ada.Characters.Handling.To_Lower (Value);
   end HTML_Lower;

   function Trim (Value : String) return String is
   begin
      return Ada.Strings.Fixed.Trim
        (Value, Line_Blanks, Line_Blanks);
   end Trim;

   function Attribute_Value (Tag, Name : String) return String is
      T     : constant String (1 .. Tag'Length) := Tag;
      L_Tag : constant String := HTML_Lower (T);
      Seek  : constant String := Name & "=";
      Pos   : Natural := Ada.Strings.Fixed.Index (L_Tag, Seek);
   begin
      if Pos = 0 then
         Pos := Ada.Strings.Fixed.Index (L_Tag, Name & " =");
      end if;

      if Pos = 0 then
         return "";
      end if;

      Pos := Pos + Name'Length;
      while Pos in T'Range
        and then (T (Pos) = ' ' or else T (Pos) = ASCII.HT)
      loop
         Pos := Pos + 1;
      end loop;

      if not (Pos in T'Range) or else T (Pos) /= '=' then
         return "";
      end if;

      Pos := Pos + 1;
      while Pos in T'Range
        and then (T (Pos) = ' ' or else T (Pos) = ASCII.HT)
      loop
         Pos := Pos + 1;
      end loop;

      if not (Pos in T'Range) then
         return "";
      end if;

      if T (Pos) = '"' or else T (Pos) = ''' then
         declare
            Quote : constant Character := T (Pos);
            Stop  : Natural := Pos + 1;
         begin
            while Stop <= T'Last and then T (Stop) /= Quote loop
               Stop := Stop + 1;
            end loop;

            if Stop <= T'Last then
               return T (Pos + 1 .. Stop - 1);
            end if;
         end;
      else
         declare
            Stop : Natural := Pos;
         begin
            while Stop <= T'Last
              and then T (Stop) /= ' '
              and then T (Stop) /= '>'
              and then T (Stop) /= ASCII.HT
            loop
               Stop := Stop + 1;
            end loop;

            return T (Pos .. Stop - 1);
         end;
      end if;

      return "";
   end Attribute_Value;

   function Rel_Contains_Me (Rel : String) return Boolean is
      Start : Positive := Rel'First;
      Stop  : Natural;
   begin
      while Start <= Rel'Last loop
         while Start <= Rel'Last
           and then (Rel (Start) = ' ' or else Rel (Start) = ASCII.HT)
         loop
            Start := Start + 1;
         end loop;

         Stop := Start;
         while Stop <= Rel'Last
           and then Rel (Stop) /= ' '
           and then Rel (Stop) /= ASCII.HT
         loop
            Stop := Stop + 1;
         end loop;

         if Stop > Start and then Rel (Start .. Stop - 1) = "me" then
            return True;
         end if;

         Start := Stop + 1;
      end loop;

      return False;
   end Rel_Contains_Me;

   function Rel_Contains_Webmention (Rel : String) return Boolean is
   begin
      return Ada.Strings.Fixed.Index (HTML_Lower (Rel), "webmention") /= 0;
   end Rel_Contains_Webmention;

   function Header_Webmention_Endpoint (Link : String) return String is
      Open_Pos  : constant Natural := Ada.Strings.Fixed.Index (Link, "<");
      Close_Pos : constant Natural := Ada.Strings.Fixed.Index (Link, ">");
   begin
      if Open_Pos /= 0
        and then Close_Pos > Open_Pos
        and then Rel_Contains_Webmention (Link)
      then
         return Link (Open_Pos + 1 .. Close_Pos - 1);
      end if;

      return "";
   end Header_Webmention_Endpoint;

   function HTML_Webmention_Endpoint (HTML : String) return String is
      Pos : Natural := HTML'First;
   begin
      while Pos <= HTML'Last loop
         declare
            Open_Pos : constant Natural :=
              Ada.Strings.Fixed.Index (HTML (Pos .. HTML'Last), "<");
         begin
            exit when Open_Pos = 0;

            declare
               Abs_Open : constant Natural := Open_Pos;
               Close_Rel : constant Natural :=
                 Ada.Strings.Fixed.Index (HTML (Abs_Open .. HTML'Last), ">");
            begin
               exit when Close_Rel = 0;

               declare
                  Abs_Close : constant Natural := Close_Rel;
                  Tag       : constant String := HTML (Abs_Open .. Abs_Close);
                  L_Tag     : constant String := HTML_Lower (Tag);
                  Href      : constant String := Attribute_Value (Tag, "href");
               begin
                  if (Starts_With (L_Tag, "<a ")
                      or else Starts_With (L_Tag, "<link "))
                    and then Href /= ""
                    and then Rel_Contains_Webmention (Tag)
                  then
                     return Href;
                  end if;

                  Pos := Abs_Close + 1;
               end;
            end;
         end;
      end loop;

      return "";
   end HTML_Webmention_Endpoint;

   function Absolute_Endpoint (Target, Endpoint : String) return String is
   begin
      return Dasyure_URL_Helpers.Absolute_Endpoint (Target, Endpoint);
   end Absolute_Endpoint;

   function Webmention_Send (Source, Target : String) return Integer is
      UA       : constant String := Dasyure_Version.Runtime_Product_Token;
      Endpoint : Unbounded_String;
      Head     : constant Dasyure_S2S_HTTP.HTTP_Result :=
        Dasyure_S2S_HTTP.Plain_Head_HTML (Target, UA, 6.0);
   begin
      if Head.Status < 200 or else Head.Status > 299 then
         return -1;
      end if;

      Endpoint := To_Unbounded_String
        (Header_Webmention_Endpoint (To_String (Head.Link)));

      if Endpoint = Null_Unbounded_String then
         declare
            Page : constant Dasyure_S2S_HTTP.HTTP_Result :=
              Dasyure_S2S_HTTP.Plain_Get_HTML (Target, UA, 6.0);
         begin
            if Page.Status < 200 or else Page.Status > 299 then
               return -1;
            end if;

            if Ada.Strings.Fixed.Index
              (To_String (Page.Content_Type), "text/html") = 0
            then
               return -2;
            end if;

            if To_String (Page.Payload) = "" then
               return -3;
            end if;

            Endpoint := To_Unbounded_String
              (HTML_Webmention_Endpoint (To_String (Page.Payload)));
         end;
      end if;

      if Endpoint /= Null_Unbounded_String then
         Endpoint := To_Unbounded_String
           (Absolute_Endpoint (Target, To_String (Endpoint)));
      end if;

      if Endpoint = Null_Unbounded_String then
         return 0;
      end if;

      declare
         Response : constant Dasyure_S2S_HTTP.HTTP_Result :=
           Dasyure_S2S_HTTP.Plain_Post_Form
             (To_String (Endpoint),
              "source=" & Source & "&target=" & Target,
              UA,
              6.0);
      begin
         if Response.Status >= 200 and then Response.Status <= 299 then
            return 1;
         end if;

         return -4;
      end;
   end Webmention_Send;
   function Content_Links (Content : String) return String_Vectors.Vector is
      Links : String_Vectors.Vector;
      Pos   : Natural := Content'First;
   begin
      while Pos <= Content'Last loop
         declare
            HTTP_Pos  : constant Natural :=
              Ada.Strings.Fixed.Index
                (Content (Pos .. Content'Last), """http://");
            HTTPS_Pos : constant Natural :=
              Ada.Strings.Fixed.Index
                (Content (Pos .. Content'Last), """https://");
            Found : Natural := 0;
         begin
            if HTTP_Pos /= 0 then
               Found := Pos + HTTP_Pos - 1;
            end if;

            if HTTPS_Pos /= 0
              and then (Found = 0 or else Pos + HTTPS_Pos - 1 < Found)
            then
               Found := Pos + HTTPS_Pos - 1;
            end if;

            exit when Found = 0;

            declare
               URL_Start : constant Natural := Found + 1;
               End_Rel   : constant Natural :=
                 Ada.Strings.Fixed.Index
                   (Content (URL_Start .. Content'Last), """");
            begin
               exit when End_Rel = 0;
               Links.Append
                 (Content (URL_Start .. End_Rel - 1));
               Pos := End_Rel + 1;
            end;
         end;
      end loop;

      return Links;
   end Content_Links;

   function HTML_Has_Rel_Me_Backlink
     (HTML  : String;
      Actor : String) return Boolean
   is
      Pos : Natural := HTML'First;
   begin
      while Pos <= HTML'Last loop
         declare
            Open_Pos : constant Natural :=
              Ada.Strings.Fixed.Index (HTML (Pos .. HTML'Last), "<");
         begin
            exit when Open_Pos = 0;

            declare
               Abs_Open : constant Natural := Open_Pos;
               Close_Rel : constant Natural :=
                 Ada.Strings.Fixed.Index (HTML (Abs_Open .. HTML'Last), ">");
            begin
               exit when Close_Rel = 0;

               declare
                  Abs_Close : constant Natural := Close_Rel;
                  Tag       : constant String := HTML (Abs_Open .. Abs_Close);
                  L_Tag     : constant String := HTML_Lower (Tag);
                  Href      : constant String := Attribute_Value (Tag, "href");
                  Rel       : constant String := Attribute_Value (Tag, "rel");
               begin
                  if (Starts_With (L_Tag, "<a ")
                      or else Starts_With (L_Tag, "<link "))
                    and then Href = Actor
                    and then Rel_Contains_Me (Rel)
                  then
                     return True;
                  end if;

                  Pos := Abs_Close + 1;
               end;
            end;
         end;
      end loop;

      return False;
   end HTML_Has_Rel_Me_Backlink;

   function Metadata_Values
     (Metadata : Dasyure_JSON.Value) return String_Vectors.Vector
   is
      use Dasyure_JSON;
      Values : String_Vectors.Vector;

      procedure Add_Object_Value
        (Name  : String;
         Value : Dasyure_JSON.Value)
      is
      begin
         pragma Unreferenced (Name);

         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            Values.Append (String'(Dasyure_JSON.Get (Value)));
         end if;
      end Add_Object_Value;
   begin
      if Dasyure_JSON.Kind (Metadata) = Dasyure_JSON.Object_Value then
         Dasyure_JSON.Iterate (Metadata, Add_Object_Value'Access);
      elsif Dasyure_JSON.Kind (Metadata) = Dasyure_JSON.String_Value then
         declare
            Text  : constant String := String'(Dasyure_JSON.Get (Metadata));
            First : Positive := Text'First;
         begin
            while First <= Text'Last loop
               declare
                  LF : constant Natural :=
                    Ada.Strings.Fixed.Index
                      (Text (First .. Text'Last), "" & ASCII.LF);
                  Last : constant Natural :=
                    (if LF = 0 then Text'Last else LF - 1);
               begin
                  if Last >= First then
                     declare
                        Line : constant String := Text (First .. Last);
                        Eq   : constant Natural :=
                          Ada.Strings.Fixed.Index (Line, "=");
                     begin
                        if Eq /= 0 and then Eq < Line'Last then
                           Values.Append (Trim (Line (Eq + 1 .. Line'Last)));
                        end if;
                     end;
                  end if;

                  exit when LF = 0;
                  First := LF + 1;
               end;
            end loop;
         end;
      end if;

      return Values;
   end Metadata_Values;

   function Webfinger_Actor
     (Handle : String) return String
   is
      use Dasyure_JSON;
      At_Pos : Natural := 0;
   begin
      if Handle'Length < 3 or else Handle (Handle'First) /= '@' then
         return "";
      end if;

      for I in Handle'First + 1 .. Handle'Last loop
         if Handle (I) = '@' then
            At_Pos := I;
            exit;
         end if;
      end loop;

      if At_Pos = 0 or else At_Pos = Handle'Last then
         return "";
      end if;

      declare
         Host : constant String := Handle (At_Pos + 1 .. Handle'Last);
         Result : constant Dasyure_S2S_HTTP.HTTP_Result :=
           Dasyure_S2S_HTTP.Plain_Get_HTML
             ("https://" & Host & "/.well-known/webfinger?resource=acct:"
              & Handle (Handle'First + 1 .. At_Pos - 1)
              & "@"
              & Host,
              Timeout => 6.0);
      begin
         if Result.Status < 200 or else Result.Status > 299 then
            return "";
         end if;

         declare
            Data : constant Dasyure_JSON.Value :=
              Read (To_String (Result.Payload));
            Links : Dasyure_JSON.Value;
         begin
            if Dasyure_JSON.Kind (Data) /= Dasyure_JSON.Object_Value
              or else not Dasyure_JSON.Has_Field (Data, "links")
              or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "links"))
                /= Dasyure_JSON.Array_Value
            then
               return "";
            end if;

            Links := Dasyure_JSON.Field (Data, "links");
            for I in 1 .. Length (Links) loop
               declare
                  Link : constant Dasyure_JSON.Value := Get (Links, I);
               begin
                  if Dasyure_JSON.Kind (Link) = Dasyure_JSON.Object_Value
                    and then String_Field (Link, "rel") = "self"
                    and then String_Field (Link, "href") /= ""
                  then
                     return String_Field (Link, "href");
                  end if;
               end;
            end loop;
         end;
      exception
         when Error : others =>
            Dasyure_Log.Error_XULF
              (Context => "queue.verify-links",
               Event   => "webfinger-failed",
               Reason  => "webfinger-actor-exception",
               File    => "src/activitypub/dasyure_queue_webmention.adb",
               Line    => 755,
               Extra   =>
                 Dasyure_Log.Field ("action", "resolve-webfinger-actor")
                 & Dasyure_Log.Field ("handle", Handle)
                 & Dasyure_Log.Field
                   ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Dasyure_Log.Field ("retry", "false"));
            return "";
      end;

      return "";
   end Webfinger_Actor;

   function Verify_Links
     (User : Dasyure_Storage.User) return Boolean
   is
      use Dasyure_JSON;
      Config   : constant Dasyure_JSON.Value := User_Config (User);
      Metadata : constant Dasyure_JSON.Value := Object_Field (Config, "metadata");
      Values   : constant String_Vectors.Vector := Metadata_Values (Metadata);
      Links    : Dasyure_JSON.Value := Dasyure_Storage.User_Links (User);
      Changed  : Boolean := False;
   begin
      if Dasyure_JSON.Kind (Links) /= Dasyure_JSON.Object_Value then
         Links := Create_Object;
      end if;

      for Value of Values loop
         declare
            Link : Unbounded_String := To_Unbounded_String (Value);
         begin
            if Length (Link) >= 3
              and then Element (Link, 1) = '@'
              and then Ada.Strings.Fixed.Index
                (Slice (Link, 2, Length (Link)), "@") /= 0
            then
               declare
                  Actor : constant String := Webfinger_Actor (To_String (Link));
               begin
                  if Actor /= "" then
                     Dasyure_JSON.Set_Field (Links, To_String (Link), Actor);
                     Changed := True;
                     Link := To_Unbounded_String (Actor);
                  end if;
               end;
            end if;

            if Starts_With (To_String (Link), "https://") then
               declare
                  Result : constant Dasyure_S2S_HTTP.HTTP_Result :=
                    Dasyure_S2S_HTTP.Plain_Get_HTML
                      (To_String (Link), Timeout => 6.0);
               begin
                  if Result.Status >= 200 and then Result.Status <= 299 then
                     if HTML_Has_Rel_Me_Backlink
                       (To_String (Result.Payload), To_String (User.Actor))
                     then
                        Dasyure_JSON.Set_Field (Links, To_String (Link), Unix_Now);
                        Changed := True;
                        Dasyure_Log.Info_XULF
                          (Context => "queue.verify-links",
                           Event   => "link-verified",
                           Reason  => "rel-me-found",
               File    => "src/activitypub/dasyure_queue_webmention.adb",
                           Line    => 809,
                           Extra   =>
                             Dasyure_Log.Field
                               ("action", "verify-link")
                             & Dasyure_Log.Field
                               ("uid", To_String (User.UID))
                             & Dasyure_Log.Field
                               ("actor", To_String (User.Actor))
                             & Dasyure_Log.Field
                               ("link", To_String (Link))
                             & Dasyure_Log.Field
                               ("status", Result.Status)
                             & Dasyure_Log.Field ("retry", "false"));
                     else
                        Dasyure_Log.Info_XULF
                          (Context => "queue.verify-links",
                           Event   => "link-not-verified",
                           Reason  => "rel-me-not-found",
                           File    =>
                             "src/activitypub/dasyure_queue_webmention.adb",
                           Line    => 824,
                           Extra   =>
                             Dasyure_Log.Field
                               ("action", "verify-link")
                             & Dasyure_Log.Field
                               ("uid", To_String (User.UID))
                             & Dasyure_Log.Field
                               ("actor", To_String (User.Actor))
                             & Dasyure_Log.Field
                               ("link", To_String (Link))
                             & Dasyure_Log.Field
                               ("status", Result.Status)
                             & Dasyure_Log.Field ("retry", "false"));
                     end if;
                  else
                     Dasyure_Log.Info_XULF
                       (Context => "queue.verify-links",
                        Event   => "link-not-verified",
                        Reason  => "http-status",
                           File    =>
                             "src/activitypub/dasyure_queue_webmention.adb",
                        Line    => 843,
                        Extra   =>
                          Dasyure_Log.Field ("action", "verify-link")
                          & Dasyure_Log.Field
                            ("uid", To_String (User.UID))
                          & Dasyure_Log.Field
                            ("actor", To_String (User.Actor))
                          & Dasyure_Log.Field ("link", To_String (Link))
                          & Dasyure_Log.Field
                            ("status", Result.Status)
                          & Dasyure_Log.Field ("retry", "false"));
                  end if;
               end;
            end if;
         end;
      end loop;

      if Changed then
         return Dasyure_Storage.Write_User_Links (User, Links);
      end if;

      return True;
   end Verify_Links;
   function User_Config
     (User : Dasyure_Storage.User) return Dasyure_JSON.Value
   is
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
   begin
      return Dasyure_JSON.Read (Read_File (Path));
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "queue.user-config",
            Event   => "read-failed",
            Reason  => "user-config-read-exception",
                        File    =>
                          "src/activitypub/dasyure_queue_webmention.adb",
            Line    => 875,
            Extra   =>
              Dasyure_Log.Field ("action", "read-user-config")
              & Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("path", Path)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_JSON.Create_Null;
   end User_Config;

   procedure Process (Source, Content : String) is
      Links : constant String_Vectors.Vector := Content_Links (Content);
   begin
      if Source = "" or else Content = "" then
         return;
      end if;

      for Target of Links loop
         declare
            Result : constant Integer := Webmention_Send (Source, Target);
         begin
            Dasyure_Log.Debug_XULF
              (Context => "queue.webmention",
               Event   => "send-result",
               Reason  => "webmention-send-complete",
               File    => "src/activitypub/dasyure_queue_webmention.adb",
               Line    => 1,
               Site    => "xulf-5ae48b88-0e0e-5ddc-8840-a507f247d78d",
               Extra   =>
                 Dasyure_Log.Field ("action", "send-webmention")
                 & Dasyure_Log.Field ("source", Source)
                 & Dasyure_Log.Field ("target", Target)
                 & Dasyure_Log.Field ("status", Result)
                 & Dasyure_Log.Field
                     ("retry",
                      (if Result >= 200 and then Result <= 299
                       then "false"
                       else "true")),
               Required_Fields => "action,source,target,status,retry");
         end;
      end loop;
   end Process;
end Dasyure_Queue_Webmention;
