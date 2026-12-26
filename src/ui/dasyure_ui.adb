with Ada.Calendar.Conversions;
with Interfaces.C;
with Ada.Calendar.Formatting;
with Ada.Characters.Handling;
with Ada.Directories;
with Ada.Exceptions;
with GNAT.MD5;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Strings.Unbounded;

with Dasyure_HTTP_Attachments;
with Dasyure_HTTP_Fields;
with Dasyure_HTTP_Parameters;
with Dasyure_HTTP_Messages;

with Dasyure_JSON;
with GNAT.SHA256;

with Dasyure_Account_Lists;
with Dasyure_ActivityPub_Helpers;
with Dasyure_Auth;
with Dasyure_Escaping_Helpers;
with Dasyure_Form_Helpers;
with Dasyure_Feeds;
with Dasyure_FS;
with Dasyure_Greeting_Helpers;
with Dasyure_Groups.Federation;
with Dasyure_Group_Port;
with Dasyure_Page;
with Dasyure_Page_Skeletons;
with Dasyure_Stats_Report;
with Dasyure_UI_Panels;
use type Dasyure_UI_Panels.Panel;
with Dasyure_HTTP_In_Boundary;
with Dasyure_HTTP_In_Helpers;
with Dasyure_Html_Sanitizer_Helpers;
with Dasyure_Instance_Health_Helpers;
with Dasyure_Log;
with Dasyure_MastoAPI;
with Dasyure_Local_Delivery;
with Dasyure_Mental_Health;
with Dasyure_Content_Type_Helpers;
with Dasyure_Misc_Format_Helpers;
with Dasyure_Number_Format_Helpers;
with Dasyure_Path_Safety_Helpers;
with Dasyure_PEM_Boundary;
with Dasyure_PEM_Helpers;
with Dasyure_Account_Expiry;
with Dasyure_Queue;
with Dasyure_Quote_Helpers;
with Dasyure_Account_Import_Helpers;
with Dasyure_Instance_Policy_Helpers;
with Dasyure_Flag_Notice;
with Dasyure_Policy_Levels;
with Dasyure_Remote_Policy;
with Dasyure_Remote_Policy_Follows;
with Dasyure_Remote_Policy_Rows;
with Dasyure_S2S_HTTP;
with Dasyure_Request_Auth;
with Dasyure_Keystore;
with Dasyure_Signing_Keystore;
with Dasyure_String_Helpers;
with Dasyure_Actor;
with Dasyure_Status_Projection;
with Dasyure_URL_Helpers;
with Dasyure_Version;
with Dasyure_Webfinger_Aliases;

package body Dasyure_UI is

   --  A form sends its lines ending in CR LF: the CR is as blank as
   --  a space, or it ends up at the end of a link.
   Line_Blanks : constant Ada.Strings.Maps.Character_Set :=
     Ada.Strings.Maps.To_Set (" " & ASCII.HT & ASCII.CR);
   use type Dasyure_JSON.Value_Kind;
   use Ada.Strings.Unbounded;
   use Dasyure_String_Helpers;
   use type Ada.Directories.File_Size;
   use type Dasyure_ActivityPub_Helpers.Interaction_Action;
   use type Dasyure_Policy_Levels.Level;
   use type Dasyure_Local_Delivery.Cursor_Status;
   use type Dasyure_Local_Delivery.Live_Count_Status;
   use type Dasyure_Local_Delivery.Window_Status;

   Semantic_Static_Prefix : constant String := "/static/semantic-ui/";
   Semantic_Static_Root   : constant String := "static/semantic-ui";
   Dasyure_Static_Prefix : constant String := "/static/dasyure/";
   Dasyure_Static_Root   : constant String := "static/dasyure";

   --  Every static asset carries the build it belongs to.  A version
   --  string written by hand is a second list that nothing forces to
   --  agree with the files it names: settings.js was fixed and its
   --  string was not, so browsers went on serving the copy in which
   --  the Moderation handlers never attached, and the Unnuke button
   --  did nothing with no error anywhere.  ui.js carried no version at
   --  all.  One build, one query, and a deploy can no longer ship a
   --  fix that nobody receives.
   function Asset (Name : String) return String
   is (Dasyure_Static_Prefix & Name & "?v=" & Dasyure_Version.Build);

   function Dasyure_UI_CSS return String is (Asset ("ui.css"));
   function Dasyure_Emoji_JS return String is (Asset ("emoji.js"));

   function PWA_Head return String is
     ("<link rel=""manifest"" href=""/manifest.webmanifest"">"
      & "<meta name=""theme-color"" content=""#000000"">"
      & "<link rel=""stylesheet"" href=""" & Asset ("theme.css") & """>"
      & "<script src=""" & Asset ("theme.js") & """></script>"
      & "<link rel=""icon"" type=""image/png"" sizes=""192x192"" href="""
      & Asset ("icons/icon-192.png") & """>"
      & "<link rel=""apple-touch-icon"" href="""
      & Asset ("icons/apple-touch-icon.png") & """>"
      & "<script defer src=""" & Asset ("pwa.js") & """></script>"
      & "<script defer src=""" & Asset ("viewer.js") & """></script>");

   function Read_File (Path : String) return String;
   procedure Write_File (Path, Data : String);
   function User_Config (User : Dasyure_Storage.User)
      return Dasyure_JSON.Value;
   function Navigation_Avatar
     (User : Dasyure_Storage.User) return String;
   function String_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : String := "") return String;
   function Boolean_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : Boolean := False) return Boolean;
   function Number_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : String := "0") return String;
   function Checked (Value : Boolean) return String;
   function HTML_String (Value : String) return String;

   --  The bio is the owner's HTML.  The public pages printed it escaped,
   --  so a reader saw its <br> as text; it goes through the sanitizer a
   --  public post goes through, and is shown as what it is.
   function Bio_HTML (Bio : String) return String;

   --  Replaces :shortcode: occurrences in already-escaped HTML with the
   --  custom-emoji image from Emojis (Mastodon shape: shortcode/url).
   --  Text inside tags is left alone so attribute values never change.
   function Emoji_HTML
     (Escaped : String;
      Emojis  : Dasyure_JSON.Value) return String;
   function Followed_Groups_Card
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User) return String;
   function JSON_File_Count (Dir : String) return Natural;
   function Public_Metadata_HTML (Metadata : String) return String;
   function Webfinger_Aliases_HTML
     (User : Dasyure_Storage.User) return String;

   Max_Key_JSON_Length : constant Natural := 32_768;

   function Contains_Unsafe_Path (Value : String) return Boolean is
   begin
      return Dasyure_Path_Safety_Helpers.Contains_Unsafe_Path (Value);
   end Contains_Unsafe_Path;

   function Read_File (Path : String) return String is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Dasyure_FS.Read_Text_File_Under (Root, Path);
   end Read_File;

   procedure Write_File (Path, Data : String) is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      if not Dasyure_FS.Write_Text_File_Under (Root, Path, Data) then
         raise Constraint_Error;
      end if;
   end Write_File;

   function User_Config (User : Dasyure_Storage.User)
      return Dasyure_JSON.Value
   is
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
   begin
      return Dasyure_JSON.Read (Read_File (Path));
   end User_Config;

   function String_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : String := "") return String renames Dasyure_JSON.String_Field;

   function Navigation_Avatar
     (User : Dasyure_Storage.User) return String
   is
      Avatar : constant String := String_Field (User_Config (User), "avatar");
   begin
      return HTML_String
        (if Avatar = ""
         then "/static/dasyure/default-icon.png"
         else Avatar);
   end Navigation_Avatar;

   function Boolean_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : Boolean := False) return Boolean renames Dasyure_JSON.Boolean_Field;

   function Number_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : String := "0") return String renames Dasyure_JSON.Number_Image_Field;

   function Webfinger_Aliases_HTML
     (User : Dasyure_Storage.User) return String
   is
      use Dasyure_JSON;
      Value  : constant Dasyure_JSON.Value :=
        Dasyure_Webfinger_Aliases.List_JSON (User);
      Result : Unbounded_String;
   begin
      if Dasyure_JSON.Kind (Value) /= Dasyure_JSON.Array_Value then
         return "<p class=""hint xeno-alias-empty"">No aliases configured.</p>";
      end if;

      declare
         Items : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
      begin
         if Length (Items) = 0 then
            return
              "<p class=""hint xeno-alias-empty"">No aliases configured.</p>";
         end if;

         Append (Result, "<div class=""ui relaxed divided list xeno-alias-list"">");
         for Index in 1 .. Length (Items) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Items, Index);
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value then
                  declare
                     Alias : constant String :=
                       HTML_String (String'(Dasyure_JSON.Get (Item)));
                  begin
                     Append
                       (Result,
                        "<div class=""item xeno-alias-item""><div class=""right "
                        & "floated content""><button type=""button"" class=""ui "
                        & "mini basic negative button xeno-alias-remove"" "
                        & "data-alias=""" & Alias & """>Remove</button></div>"
                        & "<i class=""at middle aligned icon""></i><div class=""content"">"
                        & "<code>@" & Alias & "</code></div></div>");
                  end;
               end if;
            end;
         end loop;
         Append (Result, "</div>");
      end;
      return To_String (Result);
   end Webfinger_Aliases_HTML;

   function JSON_File_Count (Dir : String) return Natural is
      Count : Natural := 0;

      procedure Count_Path (Path : String) is
         Name : constant String := Ada.Directories.Simple_Name (Path);
      begin
         if Name'Length < 7
           or else Name (Name'Last - 6 .. Name'Last) /= "_a.json"
         then
            Count := Count + 1;
         end if;
      end Count_Path;
   begin
      if not Dasyure_FS.Exists (Dir)
        or else not Dasyure_FS.Scan_Immediate_Files_Under
          (Dir, Count_Path'Access)
      then
         return 0;
      end if;

      return Count;
   exception
      when others =>
         return 0;
   end JSON_File_Count;

   function Public_Metadata_HTML (Metadata : String) return String is
      Result : Unbounded_String;
      First  : Positive := Metadata'First;
   begin
      while Metadata /= "" and then First <= Metadata'Last loop
         declare
            Stop : constant Natural :=
              Ada.Strings.Fixed.Index
                (Metadata, "" & ASCII.LF, From => First);
            Last : constant Natural :=
              (if Stop = 0 then Metadata'Last else Stop - 1);
            Raw_Line : constant String := Metadata (First .. Last);
            Line : constant String :=
              Ada.Strings.Fixed.Trim (Raw_Line, Line_Blanks, Line_Blanks);
            Separator : constant Natural :=
              Ada.Strings.Fixed.Index (Line, "=");
         begin
            if Separator > Line'First
              and then Separator < Line'Last
            then
               declare
                  Name : constant String :=
                    Ada.Strings.Fixed.Trim
                      (Line (Line'First .. Separator - 1), Line_Blanks, Line_Blanks);
                  Value : constant String :=
                    Ada.Strings.Fixed.Trim
                      (Line (Separator + 1 .. Line'Last), Line_Blanks, Line_Blanks);
               begin
                  if Name /= "" and then Value /= "" then
                     Append
                       (Result,
                        "<dt>" & HTML_String (Name) & "</dt>"
                        & "<dd>" & HTML_String (Value) & "</dd>");
                  end if;
               end;
            end if;

            exit when Stop = 0;
            First := Stop + 1;
         end;
      end loop;

      return To_String (Result);
   exception
      when others =>
         return "";
   end Public_Metadata_HTML;

   function Checked (Value : Boolean) return String is
   begin
      return Dasyure_Misc_Format_Helpers.Checked (Value);
   end Checked;




   function Followed_Groups_Card
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User) return String
   is
      use Dasyure_JSON;
      Groups : constant Dasyure_JSON.Value :=
        Dasyure_Groups.Federation.Followed_Groups
          (Dasyure_Group_Port.For_Reader (Config, User));
      Items : Unbounded_String;
      Count : Natural := 0;
   begin
      for Index in 1 .. Length (Groups) loop
         declare
            Group : constant Dasyure_JSON.Value := Get (Groups, Index);
            ID : constant String := String_Field (Group, "id");
            Preferred : constant String :=
              String_Field (Group, "preferredUsername");
            Name : constant String :=
              String_Field
                (Group, "name",
                 (if Preferred /= "" then Preferred else ID));
            Host : constant String :=
              (if Is_HTTP_URL (ID)
                 and then ID'First = 1
                 and then ID'Length <= Dasyure_URL_Helpers.Max_URL_Length
               then Dasyure_URL_Helpers.Host_Part (ID)
               else Dasyure_Storage.Instance_Hostname (ID));
            Address : constant String :=
              (if Preferred /= "" and then Host /= ""
               then "!" & Preferred & "@" & Host
               else ID);
         begin
            if ID /= "" then
               Append
                 (Items,
                  "<div class=""item xeno-followed-group-item"">"
                  & "<i class=""users icon""></i>"
                  & "<div class=""content"">"
                  & (if Is_HTTP_URL (ID)
                     then
                       "<a class=""header"" href=""" & HTML_String (ID)
                       & """>" & HTML_String (Name) & "</a>"
                     else
                       "<span class=""header"">" & HTML_String (Name)
                       & "</span>")
                  & "<div class=""description"">"
                  & HTML_String (Address) & "</div></div></div>");
               Count := Count + 1;
            end if;
         end;
      end loop;

      return
        "<section class=""xeno-csv-card xeno-account-block-card "
        & "xeno-followed-groups-card"">"
        & "<div class=""header""><i class=""users icon""></i> "
        & "Followed groups</div>"
        & "<p class=""hint"">Remote Lemmy, NodeBB and ActivityPub groups "
        & "whose follow request has been accepted.</p>"
        & (if Count = 0 then
             "<div class=""ui small message"">No followed groups.</div>"
           else
             "<div class=""ui relaxed divided list "
             & "xeno-followed-group-list"">" & To_String (Items) & "</div>")
        & "</section>";
   exception
      when others =>
         return
           "<section class=""xeno-csv-card xeno-account-block-card "
           & "xeno-followed-groups-card"">"
           & "<div class=""header""><i class=""users icon""></i> "
           & "Followed groups</div>"
           & "<div class=""ui small warning message"">The followed group "
           & "list could not be read.</div></section>";
   end Followed_Groups_Card;


   function HTML_String (Value : String) return String is
   begin
      return Dasyure_Escaping_Helpers.UI_HTML_String (Value);
   end HTML_String;

   function Bio_HTML (Bio : String) return String is
     (if Bio'Length <= Dasyure_Html_Sanitizer_Helpers.Max_Sanitize_Input_Length
        and then Bio'Last <= Natural'Last - 4096
      then Dasyure_Html_Sanitizer_Helpers.Sanitize_Content (Bio)
      else HTML_String (Dasyure_Escaping_Helpers.Strip_HTML (Bio)));

   function Emoji_HTML
     (Escaped : String;
      Emojis  : Dasyure_JSON.Value) return String
   is
      Result : Unbounded_String;
      In_Tag : Boolean := False;
      I      : Positive := Escaped'First;

      function Image_For (Shortcode : String) return String is
      begin
         for Index in 1 .. Dasyure_JSON.Length (Emojis) loop
            declare
               Item : constant Dasyure_JSON.Value :=
                 Dasyure_JSON.Get (Emojis, Index);
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
                 and then String_Field (Item, "shortcode") = Shortcode
               then
                  declare
                     URL : constant String :=
                       (if String_Field (Item, "static_url") /= ""
                        then String_Field (Item, "static_url")
                        else String_Field (Item, "url"));
                  begin
                     if Dasyure_String_Helpers.Is_HTTP_URL (URL) then
                        return "<img class=""xeno-emoji"" src="""
                          & HTML_String (URL) & """ alt="":"
                          & HTML_String (Shortcode) & ":"" title="":"
                          & HTML_String (Shortcode) & ":"">";
                     end if;
                  end;
               end if;
            end;
         end loop;
         return "";
      end Image_For;
   begin
      if Dasyure_JSON.Kind (Emojis) /= Dasyure_JSON.Array_Value
        or else Dasyure_JSON.Length (Emojis) = 0
      then
         return Escaped;
      end if;
      while I <= Escaped'Last loop
         if In_Tag then
            Append (Result, Escaped (I));
            In_Tag := Escaped (I) /= '>';
            I := I + 1;
         elsif Escaped (I) = '<' then
            In_Tag := True;
            Append (Result, Escaped (I));
            I := I + 1;
         elsif Escaped (I) = ':' then
            declare
               J : Positive := I + 1;
            begin
               while J <= Escaped'Last
                 and then Escaped (J) in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_'
               loop
                  J := J + 1;
               end loop;
               if J > I + 1 and then J <= Escaped'Last
                 and then Escaped (J) = ':'
               then
                  declare
                     Image : constant String :=
                       Image_For (Escaped (I + 1 .. J - 1));
                  begin
                     if Image /= "" then
                        Append (Result, Image);
                        I := J + 1;
                     else
                        Append (Result, ':');
                        I := I + 1;
                     end if;
                  end;
               else
                  Append (Result, ':');
                  I := I + 1;
               end if;
            end;
         else
            Append (Result, Escaped (I));
            I := I + 1;
         end if;
      end loop;
      return To_String (Result);
   exception
      when others =>
         return Escaped;
   end Emoji_HTML;

   function Greeting_Page
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Static_Template_Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Full_Name (Dasyure_Static_Root),
           "greeting.html");
      Basedir_Template_Path : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "greeting.html");
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Template : Unbounded_String;
      Users : Unbounded_String;
      Search : Dasyure_FS.Search_Type;
      Ent : Ada.Directories.Directory_Entry_Type;
      Filter : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Directory => True, others => False];

      function Default_Template return String is
      begin
         return "<!DOCTYPE html>" & ASCII.LF
           & "<html lang=""en""><head>"
           & "<meta charset=""utf-8"">"
           & "<meta name=""viewport"" content=""width=device-width,"
           & " initial-scale=1"">"
           & "<title>%instance_title% · %host%</title>"
           & "<link rel=""stylesheet"" href=""/static/semantic-ui/"
           & "semantic.journal.min.css"">"
           & "<link rel=""stylesheet"" href=""" & Dasyure_UI_CSS & """>"
           & PWA_Head
           & "</head><body class=""xeno-landing"">"
           & "<header class=""xeno-top""><div class=""xeno-shell "
           & "xeno-landing-topbar""><a class=""xeno-landing-brand"" "
           & "href=""/""><img src=""/static/dasyure/"
           & "emblem.png"" alt="""">%host%</a>"
           & "%top_action%</div></header>"
           & "<main class=""xeno-shell xeno-landing-main"">"
           & "<section class=""xeno-landing-hero""><div class="""
           & "xeno-landing-kicker"">Independent Fediverse instance</div>"
           & "<h1>%instance_title%</h1><div class=""xeno-landing-host"">"
           & "%host%</div><p class=""xeno-landing-description"">"
           & "%instance_description%</p><div class=""xeno-landing-actions"">"
           & "%account_request_action%%admin_profile_action%</div></section>"
           & "<section class=""xeno-landing-grid"">%account_request%"
           & "<article class=""ui segment xeno-landing-info""><i class="""
           & "satellite dish icon""></i><div><h2>About this instance</h2>"
           & "<p>%instance_about%</p>"
           & "</div></article></section>"
           & "<section class=""xeno-landing-users""><div class="""
           & "xeno-landing-section-heading""><div><span>Community</span>"
           & "<h2>Local users</h2></div></div>%userlist%</section>"
           & "</main><footer class=""xeno-landing-footer xeno-shell"">"
           & "Powered by Dasyure %version% · ActivityPub</footer>"
           & "</body></html>" & ASCII.LF;
      end Default_Template;

      function Safe_Read_Template (Path : String) return String is
      begin
         return Read_File (Path);
      exception
         when Error : others =>
            Dasyure_Log.Error_XULF
              (Context => "ui.greeting",
               Event   => "template-skipped",
               Reason  => "template-read-exception",
               File    => "src/ui/dasyure_ui.adb",
               Line    => 278,
               Extra   =>
                 Dasyure_Log.Field ("template-path", Path)
                 & Dasyure_Log.Field
                     ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Dasyure_Log.Field ("retry", "false"));
            return "";
      end Safe_Read_Template;

      procedure Append_Greeting_Template
        (Page                   : in out Dasyure_Page.Page;
         Source                 : String;
         Host                   : String;
         Title                  : String;
         Description            : String;
         About                  : String;
         Account_Request_Action : String;
         Admin_Profile_Action   : String;
         Top_Action             : String;
         Account_Request        : String;
         Admin_Email            : String;
         Users                  : Unbounded_String;
         Version                : String)
      is
         Cursor : Integer := Source'First;
         Has_Manifest : constant Boolean :=
           Ada.Strings.Fixed.Index (Source, "rel=""manifest""") /= 0;

         procedure Consume (Token, Value : String) is
         begin
            Dasyure_Page.Add (Page, Value);
            Cursor := Cursor + Token'Length;
         end Consume;
      begin
         while Cursor <= Source'Last loop
            declare
               Tail : constant String := Source (Cursor .. Source'Last);
            begin
               if Dasyure_String_Helpers.Starts_With (Tail, "%host%") then
                  Consume ("%host%", Host);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%instance_title%")
               then
                  Consume ("%instance_title%", Title);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%instance_description%")
               then
                  Consume ("%instance_description%", Description);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%instance_about%")
               then
                  Consume ("%instance_about%", About);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%account_request_action%")
               then
                  Consume
                    ("%account_request_action%", Account_Request_Action);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%admin_profile_action%")
               then
                  Consume ("%admin_profile_action%", Admin_Profile_Action);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%top_action%")
               then
                  Consume ("%top_action%", Top_Action);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%account_request%")
               then
                  Consume ("%account_request%", Account_Request);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%admin_email%")
               then
                  Consume ("%admin_email%", Admin_Email);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%userlist%")
               then
                  if Length (Users) = 0 then
                     Dasyure_Page.Add
                       (Page,
                        "<div class=""ui message"">No local users are "
                        & "published by this instance.</div>");
                  else
                     Dasyure_Page.Add
                       (Page,
                        "<div class=""ui two stackable cards "
                        & "xeno-landing-user-list"">" & ASCII.LF);
                     Dasyure_Page.Add (Page, Users);
                     Dasyure_Page.Add (Page, "</div>");
                  end if;
                  Cursor := Cursor + 10;
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "?v=%version%")
               then
                  --  An asset link, not text to read: it carries the build
                  --  as Asset does. Done here and not in the template so a
                  --  node's own copy of the greeting gets it too.
                  Consume ("?v=%version%", "?v=" & Dasyure_Version.Build);
               elsif Dasyure_String_Helpers.Starts_With
                 (Tail, "%version%")
               then
                  Consume ("%version%", Version);
               elsif not Has_Manifest
                 and then Dasyure_String_Helpers.Starts_With (Tail, "</head>")
               then
                  Dasyure_Page.Add (Page, PWA_Head);
                  Consume ("</head>", "</head>");
               else
                  Dasyure_Page.Add (Page, Source (Cursor .. Cursor));
                  Cursor := Cursor + 1;
               end if;
            end;
         end loop;
      end Append_Greeting_Template;
   begin
      if Dasyure_FS.Exists (Basedir_Template_Path) then
         Template :=
           To_Unbounded_String (Safe_Read_Template (Basedir_Template_Path));
      end if;

      if Dasyure_Greeting_Helpers.Use_Bundled_Template
        (To_String (Template))
      then
         Dasyure_Log.Debug_XULF
           (Context => "ui.greeting",
            Event   => "template-selected",
            Reason  => "generated-default-upgraded",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 505,
            Site    => "xulf-429d8f38-1b54-48ee-a807-66448c894e16",
            Extra   =>
              Dasyure_Log.Field ("template-path", Basedir_Template_Path)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "template-path,retry");
         Template := Null_Unbounded_String;
      end if;

      if Length (Template) = 0
        and then Dasyure_FS.Exists (Static_Template_Path)
      then
         Template :=
           To_Unbounded_String (Safe_Read_Template (Static_Template_Path));
      end if;

      if Length (Template) = 0 then
         Template := To_Unbounded_String (Default_Template);
      end if;

      if Dasyure_FS.Exists (User_Root) then
         Dasyure_FS.Start_Search (Search, User_Root, "*", Filter);
         while Dasyure_FS.More_Entries (Search) loop
            Dasyure_FS.Get_Next_Entry (Search, Ent);
            declare
               UID : constant String := Ada.Directories.Simple_Name (Ent);
               User : Dasyure_Storage.User;
            begin
               if UID /= "."
                 and then UID /= ".."
                 and then Dasyure_Storage.Open_User (Config, UID, User)
                 --  Feed accounts are not the people who live here.
                 and then not User.Feed
               then
                  declare
                     Data : constant Dasyure_JSON.Value :=
                       User_Config (User);
                     Name : constant String :=
                       String_Field (Data, "name", UID);
                     Avatar : constant String := String_Field (Data, "avatar");
                     Name_Emojis : constant Dasyure_JSON.Value :=
                       Dasyure_JSON.Field
                         (Dasyure_Status_Projection.Tag_Fields
                            (Dasyure_JSON.Read
                               (Dasyure_Actor.Actor_JSON (User, Config))),
                          "emojis");
                  begin
                     Append
                       (Users,
                        "<a class=""ui fluid card xeno-landing-user"" "
                        & "href=""/" & HTML_String (UID) & """>"
                        & (if Avatar = ""
                           then "<div class=""xeno-landing-user-placeholder"">"
                             & "<i class=""user outline icon""></i></div>"
                           else "<div class=""image""><img loading=""lazy"" "
                             & "alt="""" src=""" & HTML_String (Avatar)
                             & """></div>")
                        & "<div class=""content""><div class=""header"">"
                        & Emoji_HTML (HTML_String (Name), Name_Emojis)
                        & "</div><div class=""meta"">@"
                        & HTML_String (UID) & "@"
                        & HTML_String (To_String (Config.Host))
                        & "</div></div></a>" & ASCII.LF);
                  end;
               end if;
            exception
               when Error : others =>
                  Dasyure_Log.Debug_XULF
                    (Context => "ui.greeting",
                     Event   => "user-skipped",
                     Reason  => "user-render-exception",
                     File    => "src/ui/dasyure_ui.adb",
                     Line    => 338,
                     Site    => "xulf-016fc55b-9a10-4a0a-aeed-07823087f636",
                     Extra   =>
                       Dasyure_Log.Field ("uid", UID)
                       & Dasyure_Log.Field
                           ("exception", Ada.Exceptions.Exception_Name (Error))
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields => "uid,exception,retry");
            end;
         end loop;
         Dasyure_FS.End_Search (Search);
      end if;

      declare
         Public_Profile : constant Dasyure_Server_Config.Public_Profile :=
           Dasyure_Server_Config.Load_Public_Profile (Config);
         Host : constant String := HTML_String (To_String (Config.Host));
         Raw_Title : constant String := To_String (Config.Title);
         Title : constant String :=
           HTML_String
             ((if Raw_Title = "" then To_String (Config.Host) else Raw_Title));
         Raw_Description : constant String :=
           To_String (Config.Short_Description);
         Description_OK : constant Boolean :=
           Dasyure_Greeting_Helpers.Description_Within_Limit
             (Raw_Description);
         Description : constant String :=
           HTML_String
             ((if Raw_Description = "" or else not Description_OK
               then "An independent Fediverse instance running Dasyure "
                 & "and using the ActivityPub protocol."
               else Raw_Description));
         Raw_About : constant String := To_String (Public_Profile.About);
         About : constant String :=
           HTML_String
             ((if Raw_About = ""
                  or else not
                    Dasyure_Greeting_Helpers.Description_Within_Limit
                      (Raw_About)
               then Dasyure_Greeting_Helpers.Default_About
               else Raw_About));
         Admin_Email_Raw : constant String :=
           (if Dasyure_Form_Helpers.Is_Email_Safe
                  (To_String (Public_Profile.Admin_Email))
            then To_String (Public_Profile.Admin_Email)
            else "");
         Admin_Email : constant String := HTML_String (Admin_Email_Raw);
         Admin_Account : constant String :=
           To_String (Config.Admin_Account);
         Viewer_UID : constant String :=
           Dasyure_Request_Auth.Existing_Credential_UID (Request, Config);
         Account_Request_Action : constant String :=
           (if Admin_Email_Raw = "" then ""
            else "<a class=""ui primary large button"" href=""mailto:"
              & Admin_Email & """><i class=""mail icon""></i>Request an "
              & "account</a>");
         Admin_Profile_Action : constant String :=
           (if Dasyure_Greeting_Helpers.Show_Admin_Profile
                 (Viewer_UID, Admin_Account)
            then "<a class=""ui basic large button"" href=""/"
              & HTML_String (Admin_Account)
              & """><i class=""user shield icon""></i>Administrator</a>"
            else "");
         Top_Action : constant String :=
           (if Dasyure_Greeting_Helpers.Show_Dashboard (Viewer_UID)
            then "<a class=""ui inverted basic button"" href=""/"
              & HTML_String (Viewer_UID)
              & "/admin""><i class=""home icon""></i>Dashboard</a>"
            else "<a class=""ui inverted basic button"" href=""/oauth/"
              & "dasyure-ui-login""><i class=""sign in alternate icon""></i>"
              & "Login</a>");
         Account_Request : constant String :=
           "<article class=""ui segment xeno-landing-info""><i class="""
           & "user plus icon""></i><div><h2>Request an account</h2>"
           & (if Admin_Email_Raw = ""
              then "<p>There is no automatic sign-up. Account creation is "
                & "handled manually by this instance's administrator.</p>"
              else "<p>There is no automatic sign-up. To request an account, "
                & "write to <a href=""mailto:" & Admin_Email & """>"
                & Admin_Email & "</a>.</p>")
           & "</div></article>";
         Page : Dasyure_Page.Page;
      begin
         if not Description_OK then
            Dasyure_Log.Debug_XULF
              (Context => "ui.greeting",
               Event   => "description-fallback",
               Reason  => "configured-description-too-long",
               File    => "src/ui/dasyure_ui.adb",
               Line    => 662,
               Site    => "xulf-a7d569da-a7b8-45df-a045-404261316ac8",
               Extra   =>
                 Dasyure_Log.Field
                   ("description-bytes", Natural'Image (Raw_Description'Length))
                 & Dasyure_Log.Field
                     ("max-bytes",
                      Positive'Image
                        (Dasyure_Greeting_Helpers.Max_Description_Length))
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields => "description-bytes,max-bytes,retry");
         end if;

         Append_Greeting_Template
           (Page                   => Page,
            Source                 => To_String (Template),
            Host                   => Host,
            Title                  => Title,
            Description            => Description,
            About                  => About,
            Account_Request_Action => Account_Request_Action,
            Admin_Profile_Action   => Admin_Profile_Action,
            Top_Action             => Top_Action,
            Account_Request        => Account_Request,
            Admin_Email            => Admin_Email,
            Users                  => Users,
            Version                => HTML_String (Dasyure_Version.Full_Version));
         return Dasyure_Page.Respond (Page, "text/html; charset=utf-8");
      end;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.greeting",
            Event   => "render-failed",
            Reason  => "render-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 381,
            Extra   =>
              Dasyure_Log.Field ("basedir", To_String (Config.Basedir))
              & Dasyure_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500,
            "cannot render greeting page" & ASCII.LF,
            "text/plain");
   end Greeting_Page;

   --  The head of the small pages a visitor from another site lands
   --  on before they have signed in: authorize_interaction and share.
   function Visitor_Page_Head (Host, Title : String) return String is
     ("<!DOCTYPE html>" & ASCII.LF
            & "<html>" & ASCII.LF
            & "<head>" & ASCII.LF
            & "<title>" & Host & " " & Title & "</title>" & ASCII.LF
            & "<meta content=""width=device-width, initial-scale=1,"
            & " minimum-scale=1, user-scalable=no"" name=""viewport"">"
            & "<link rel=""stylesheet"" href=""/static/semantic-ui/"
            & "semantic.journal.min.css"">" & ASCII.LF
            & "<style>:root{color-scheme:light}"
            & "body.xeno-oauth{min-height:100vh;margin:0;display:flex;"
            & "align-items:center;justify-content:center;background:#f7f7f8;"
            & "padding:1.25rem}"
            & ".xeno-oauth-box{width:min(100%,28rem)}"
            & ".xeno-oauth-title{text-align:center;margin-bottom:1.5rem}"
            & ".xeno-oauth-form{background:#fff;border:1px solid"
            & " rgba(34,36,38,.15);border-radius:6px;padding:1.5rem;"
            & "box-shadow:0 1px 2px rgba(0,0,0,.04)}"
            & ".xeno-oauth-form label{color:#222!important}"
            & ".xeno-oauth-form input[type=text]"
            & "{background:#fff!important;color:#111!important;"
            & "caret-color:#111!important;border-color:#c7c9d1!important}"
            & ".xeno-oauth-uri{word-break:break-all;color:#555;"
            & "font-size:.9rem}"
            & ".xeno-oauth-submit{min-height:3.25rem;font-size:1.15rem"
            & "!important}"
            & "@media(max-width:480px){body.xeno-oauth{align-items:"
            & "flex-start;padding:1rem;padding-top:12vh}"
            & ".xeno-oauth-form{padding:1rem}"
            & ".xeno-oauth-submit{width:100%}}"
            & "</style>" & ASCII.LF
            & PWA_Head & ASCII.LF
            & "</head>" & ASCII.LF);

   function Authorize_Interaction_Page
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Raw_URI : constant String := Dasyure_HTTP_Request.Parameter (Request, "uri");
      Action  : constant String := Dasyure_HTTP_Request.Parameter (Request, "action");
      On_Success : constant String :=
        Dasyure_HTTP_Request.Parameter (Request, "on-success");
      On_Cancel : constant String :=
        Dasyure_HTTP_Request.Parameter (Request, "on-cancel");
      Host    : constant String := HTML_String (To_String (Config.Host));

      --  The action the link named comes chosen; with none, the thing
      --  is only opened (FEP-3b86 Object).
      function Option (Value, Label : String) return String is
        ("<option value=""" & Value & """"
         & (if Value = Action
              or else (Value = "Boost" and then Action = "Announce")
              or else (Value = "View" and then Action = "")
            then " selected"
            else "")
         & ">" & Label & "</option>");
      Proto   : constant String := To_String (Config.Protocol);
      Safe    : constant Boolean :=
        Raw_URI /= ""
        and then Dasyure_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
          (Raw_URI);
   begin
      Dasyure_Log.Debug_XULF
        (Context => "ui.authorize_interaction",
         Event   => "request",
         Reason  => (if Safe then "safe-uri" else "unsafe-or-missing-uri"),
         File    => "src/ui/dasyure_ui.adb",
         Line    => 423,
         Site    => "xulf-6b9b6b0e-2b4e-4d7e-9c9b-3b9a3f6a7c11",
         Extra   =>
           Dasyure_Log.Field ("uri", Raw_URI)
           & Dasyure_Log.Field ("safe", (if Safe then "true" else "false")),
         Required_Fields => "uri,safe");

      if not Safe then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "bad uri" & ASCII.LF, "text/plain");
      end if;

      declare
         Escaped_URI : constant String := HTML_String (Raw_URI);
         Page : Dasyure_Page.Page;
      begin
         Dasyure_Page.Add
           (Page, Visitor_Page_Head (Host, "authorize interaction"));
         Dasyure_Page.Add
           (Page,
            "<body class=""xeno-oauth""><main class=""xeno-oauth-box"">"
            & "<h1 class=""ui header xeno-oauth-title"">"
            & Host
            & " authorize interaction</h1>" & ASCII.LF
            & "<form method=""get"" class=""ui form xeno-oauth-form"""
            & " accept-charset=""UTF-8"" action="""
            & Proto & "://" & Host & "/auth-int-bridge"">" & ASCII.LF
            & "<div class=""field""><label>Action</label>"
            & "<select name=""action"" class=""ui fluid dropdown"">");
         Dasyure_Page.Add (Page, Option ("View", "Open"));
         Dasyure_Page.Add (Page, Option ("Follow", "Follow"));
         Dasyure_Page.Add (Page, Option ("Like", "Like"));
         Dasyure_Page.Add (Page, Option ("Boost", "Boost"));
         Dasyure_Page.Add (Page, Option ("Dislike", "Dislike"));
         Dasyure_Page.Add
           (Page,
            "</select></div>" & ASCII.LF
            & "<input type=""hidden"" name=""on-success"" value="""
            & HTML_String (On_Success) & """>"
            & "<input type=""hidden"" name=""on-cancel"" value="""
            & HTML_String (On_Cancel) & """>" & ASCII.LF
            & "<p class=""xeno-oauth-uri"">" & Escaped_URI & "</p>" & ASCII.LF
            & "<input type=""hidden"" name=""id"" value="""
            & Escaped_URI & """>" & ASCII.LF
            & "<div class=""field""><label>Login</label>"
            & "<input type=""text"" name=""login"""
            & " autocapitalize=""none"" autocorrect=""off"""
            & " spellcheck=""false"" required=""required""></div>" & ASCII.LF
            & "<button class=""ui primary fluid button xeno-oauth-submit"""
            & " type=""submit"">OK</button>" & ASCII.LF
            & "</form></main></body></html>" & ASCII.LF);
         return Dasyure_Page.Respond (Page, "text/html; charset=utf-8");
      end;
   end Authorize_Interaction_Page;

   function Leave_Page
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      To   : constant String := Dasyure_HTTP_Request.Parameter (Request, "to");
      Host : constant String := HTML_String (To_String (Config.Host));
      Body_HTML : constant String :=
        (if To = "(close)" then
           "<p>Done. This window can be closed.</p>"
           & "<script>window.close();</script>"
         elsif Dasyure_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI (To)
         then
           "<p>Done. The site you came from asks to take you back to:</p>"
           & "<p class=""xeno-oauth-uri"">" & HTML_String (To) & "</p>"
           & "<a class=""ui primary fluid button xeno-oauth-submit"""
           & " rel=""noopener noreferrer"" href=""" & HTML_String (To)
           & """>Go there</a>"
         else
           "<p>Done.</p><a class=""ui fluid button"" href=""/"">"
           & Host & "</a>");
   begin
      --  Never a redirect: a link elsewhere is shown, and the visitor
      --  follows it or not, so this host cannot be made to send people
      --  to a page they did not see named.
      declare
         Page : Dasyure_Page.Page;
      begin
         Dasyure_Page.Add (Page, Visitor_Page_Head (Host, "done"));
         Dasyure_Page.Add
           (Page,
            "<body class=""xeno-oauth""><main class=""xeno-oauth-box"">"
            & "<div class=""ui form xeno-oauth-form"">");
         Dasyure_Page.Add (Page, Body_HTML);
         Dasyure_Page.Add
           (Page, "</div></main></body></html>" & ASCII.LF);
         return Dasyure_Page.Respond (Page, "text/html; charset=utf-8");
      end;
   end Leave_Page;

   function Share_Page
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Text  : constant String := Dasyure_HTTP_Request.Parameter (Request, "text");
      Login : constant String := Dasyure_HTTP_Request.Parameter (Request, "login");
      Host  : constant String := HTML_String (To_String (Config.Host));
      Proto : constant String := To_String (Config.Protocol);
      User  : Dasyure_Storage.User;

      --  A parameter of the link, passed on to the Home page as it came.
      function Carried (Name : String) return String is
         Value : constant String :=
           Dasyure_HTTP_Request.Parameter (Request, Name);
      begin
         return (if Value = "" then ""
                 else "&" & Name & "="
                      & Dasyure_Escaping_Helpers.URL_Query_Encode (Value));
      end Carried;

      function Hidden (Name : String) return String is
        ("<input type=""hidden"" name=""" & Name & """ value="""
         & HTML_String (Dasyure_HTTP_Request.Parameter (Request, Name))
         & """>");
   begin
      --  The second step: the visitor said who they are, and their Home
      --  opens with the text in the box.  Nothing is posted here; they
      --  post it there, signed in, or not at all.
      if Login /= "" then
         if not Dasyure_Storage.Open_User (Config, Login, User) then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF,
               "text/plain");
         end if;
         declare
            Target : constant String :=
              To_String (Config.Baseurl) & "/"
              & Dasyure_Escaping_Helpers.URL_Query_Encode (Login)
              & "/admin?share="
              & Dasyure_Escaping_Helpers.URL_Query_Encode (Text)
              & Carried ("inReplyTo") & Carried ("on-success")
              & Carried ("on-cancel");
            Result : Dasyure_HTTP_Response.Data :=
              Dasyure_HTTP_Response.Acknowledge
                (Dasyure_HTTP_Messages.S303, Target,
                 "text/html; charset=utf-8");
         begin
            Dasyure_HTTP_Response.Set_Location (Result, Target);
            return Result;
         end;
      end if;

      declare
         Page : Dasyure_Page.Page;
      begin
         Dasyure_Page.Add (Page, Visitor_Page_Head (Host, "share"));
         Dasyure_Page.Add
           (Page,
            "<body class=""xeno-oauth""><main class=""xeno-oauth-box"">"
            & "<h1 class=""ui header xeno-oauth-title"">"
            & Host & " share</h1>" & ASCII.LF
            & "<form method=""get"" class=""ui form xeno-oauth-form"""
            & " accept-charset=""UTF-8"" action="""
            & Proto & "://" & Host & "/share"">" & ASCII.LF
            & "<p class=""xeno-oauth-uri"">" & HTML_String (Text) & "</p>"
            & ASCII.LF
            & "<input type=""hidden"" name=""text"" value="""
            & HTML_String (Text) & """>");
         Dasyure_Page.Add (Page, Hidden ("inReplyTo"));
         Dasyure_Page.Add (Page, Hidden ("on-success"));
         Dasyure_Page.Add (Page, Hidden ("on-cancel"));
         Dasyure_Page.Add
           (Page,
            ASCII.LF
            & "<div class=""field""><label>Login</label>"
            & "<input type=""text"" name=""login"""
            & " autocapitalize=""none"" autocorrect=""off"""
            & " spellcheck=""false"" required=""required""></div>" & ASCII.LF
            & "<button class=""ui primary fluid button xeno-oauth-submit"""
            & " type=""submit"">OK</button>" & ASCII.LF
            & "</form></main></body></html>" & ASCII.LF);
         return Dasyure_Page.Respond (Page, "text/html; charset=utf-8");
      end;
   end Share_Page;

   function Auth_Interaction_Bridge
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Login  : constant String := Dasyure_HTTP_Request.Parameter (Request, "login");
      ID     : constant String := Dasyure_HTTP_Request.Parameter (Request, "id");
      Action : constant String := Dasyure_HTTP_Request.Parameter (Request, "action");
      On_Success : constant String :=
        Dasyure_HTTP_Request.Parameter (Request, "on-success");
      On_Cancel : constant String :=
        Dasyure_HTTP_Request.Parameter (Request, "on-cancel");
      User   : Dasyure_Storage.User;
      Kind   : constant Dasyure_ActivityPub_Helpers.Interaction_Action :=
        Dasyure_ActivityPub_Helpers.Parse_Interaction_Action (Action);
      View   : constant Boolean := Action = "View";
      Valid  : constant Boolean :=
        Login /= ""
        and then ID /= ""
        and then (View
                  or else Kind /= Dasyure_ActivityPub_Helpers.Interaction_Invalid)
        and then Dasyure_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI (ID)
        and then Dasyure_Storage.Open_User (Config, Login, User);
   begin
      Dasyure_Log.Debug_XULF
        (Context => "ui.auth_int_bridge",
         Event   => "request",
         Reason  => (if Valid then "valid-bridge-request"
                     else "invalid-bridge-request"),
         File    => "src/ui/dasyure_ui.adb",
         Line    => 526,
         Site    => "xulf-1a7c9f3d-8e2a-4b7a-9d1a-5f6e2b7c9a44",
         Extra   =>
           Dasyure_Log.Field ("login", Login)
           & Dasyure_Log.Field ("id", ID)
           & Dasyure_Log.Field ("action", Action)
           & Dasyure_Log.Field ("valid", (if Valid then "true" else "false")),
         Required_Fields => "login,id,action,valid");

      if not Valid then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
      end if;

      declare
         --  To open the thing is to look it up, which the search page
         --  does and fetches it when it is not here yet.
         Target : constant String :=
           To_String (Config.Baseurl) & "/"
           & Dasyure_Escaping_Helpers.URL_Query_Encode (Login)
           & (if View then
                "/admin/search?q="
                & Dasyure_Escaping_Helpers.URL_Query_Encode (ID)
              else
                "/authorize_interaction?action="
                & Dasyure_Escaping_Helpers.URL_Query_Encode (Action)
                & "&id=" & Dasyure_Escaping_Helpers.URL_Query_Encode (ID)
                & "&on-success="
                & Dasyure_Escaping_Helpers.URL_Query_Encode (On_Success)
                & "&on-cancel="
                & Dasyure_Escaping_Helpers.URL_Query_Encode (On_Cancel));
         Result : Dasyure_HTTP_Response.Data :=
           Dasyure_HTTP_Response.Acknowledge
             (Dasyure_HTTP_Messages.S303, Target, "text/html; charset=utf-8");
      begin
         Dasyure_HTTP_Response.Set_Location (Result, Target);
         return Result;
      end;
   end Auth_Interaction_Bridge;

   function Content_Type (Path : String) return String is
   begin
      return Dasyure_Content_Type_Helpers.UI_Static_Content_Type (Path);
   end Content_Type;

   --  The black column down the left, rendered from the table and
   --  nowhere else.  An item appears because there is a row, and the
   --  row is the same one the router resolves against, so a link here
   --  always leads somewhere and everywhere reachable is listed.
   function Settings_Sidebar
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      Active : Dasyure_UI_Panels.Panel) return String
   is
      Actor : constant String := HTML_String (To_String (User.Actor));
      UID   : constant String := HTML_String (To_String (User.UID));
      Is_Admin : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
      Out_HTML : Unbounded_String;
   begin
      Append
        (Out_HTML,
         "<nav class=""ui vertical inverted menu xeno-admin-side"""
         & " aria-label=""Settings sections"">"
         & "<div class=""brand""><strong>Settings</strong>"
         & "<span>@" & UID & "</span></div>");
      for P in Dasyure_UI_Panels.Panel loop
         if Dasyure_UI_Panels.Visible_To (P, Is_Admin) then
            Append
              (Out_HTML,
               "<a class=""item"
               & (if P = Active then " active" else "")
               & """ href=""" & Actor & "/admin/settings/"
               & Dasyure_UI_Panels.Layout (P).Slug.all & """>"
               & "<i class=""" & Dasyure_UI_Panels.Layout (P).Icon.all
               & " icon""></i>"
               --  Shouted where it is the instance's business and
               --  spoken where it is only the reader's, so an admin
               --  can tell at a glance which switches move the ground
               --  under everybody's feet.
               & (if Dasyure_UI_Panels.Layout (P).Admin_Only
                  then Ada.Characters.Handling.To_Upper
                         (Dasyure_UI_Panels.Layout (P).Label.all)
                  else Dasyure_UI_Panels.Layout (P).Label.all)
               & "</a>");
         end if;
      end loop;
      Append (Out_HTML, "</nav>");
      return To_String (Out_HTML);
   end Settings_Sidebar;

   --  The rules the administrative pages share.  They used to be
   --  typed into the settings page only, which is why the pages
   --  added beside it sprawled: the central strip is one of these
   --  lines, and a page without them has no strip at all.
   function Admin_Styles return String is
     ("<style>"
     & "body{margin:0;background:#fff;color:#111;}"
     & ".xeno-top{background:#000;color:#fff;}"
     & ".xeno-top .item{color:#fff!important;font-weight:700!important;}"
     & ".xeno-user-item{display:flex!important;align-items:center;}"
     & ".xeno-shell{max-width:1120px;margin:0 auto;padding:1rem;}"
     & ".xeno-main{padding-top:1.25rem;}"
     & ".xeno-plain{border:1px solid #ddd;box-shadow:none;}"
     & ".xeno-settings{border:0;box-shadow:none;padding:0!important;}"
     & ".xeno-settings textarea{min-height:7rem;resize:vertical;}"
     & ".xeno-settings-head{display:flex;gap:1rem;align-items:flex-start;"
     & "justify-content:space-between;margin-bottom:1rem;}"
     & ".xeno-settings-grid{display:grid;grid-template-columns:"
     & "minmax(0,1fr) "
     & "minmax(18rem,.65fr);gap:1rem;align-items:start;}"
     & ".xeno-settings-panel{border:1px solid #ddd;border-radius:8px;"
     & "background:#fff;padding:1.15rem;}"
     & ".xeno-settings-panel+.xeno-settings-panel{margin-top:1rem;}"
     & ".xeno-settings-preview img{display:block;max-width:100%;"
     & "border-radius:6px;border:1px solid #ddd;background:#f4f4f4;}"
     & ".xeno-settings-avatar{width:5rem;height:5rem;object-fit:cover;}"
     & ".xeno-settings-banner{width:100%;aspect-ratio:3.2/1;"
     & "object-fit:cover;}"
     & ".xeno-settings .hint{color:#666;font-size:.9rem;"
     & "margin-top:.25rem;}"
     & ".xeno-upload-limit{color:#666;font-size:.82rem;font-weight:400;"
     & "margin-left:.35rem;}"
     & ".xeno-alias-controls{display:flex;gap:.5rem;align-items:stretch;}"
     & ".xeno-alias-controls .input{flex:1 1 auto;}"
     & ".xeno-alias-item code{overflow-wrap:anywhere;}"
     & ".xeno-alias-result{margin-top:.75rem!important;}"
     & ".xeno-settings-actions{display:flex;gap:.75rem;align-items:center;"
     & "justify-content:flex-end;margin-top:1rem;}"
     & ".xeno-build-info{display:block!important;width:max-content;"
     & "max-width:100%;margin:0 0 1rem!important;}"
     & ".xeno-advanced-tools{margin:1rem 0 0;}"
     & ".xeno-advanced-left{width:min(calc((100% - 1rem)/1.65),"
     & "calc(100% - 19rem));max-width:100%;}"
     & ".xeno-csv-stack{display:grid;grid-template-columns:1fr;gap:1rem;}"
     & ".xeno-csv-card{border:1px solid #ddd;border-radius:8px;"
     & "background:#fff;padding:1rem;}"
     & ".xeno-csv-card .header{font-weight:700;margin-bottom:.5rem;}"
     & ".xeno-resettling-grid{display:grid;grid-template-columns:1fr 1fr;"
     & "gap:1rem;margin-top:1rem;}"
     & ".xeno-resettling-step{border:1px solid #ddd;border-radius:8px;"
     & "padding:1rem;background:#fafafa;}"
     & ".xeno-resettling-step h4{margin-top:0;}"
     & ".xeno-resettling-divider{border:0;border-top:1px solid #ddd;"
     & "margin:1.25rem 0;}"
     & "@media(max-width:820px){.xeno-settings-head,"
     & ".xeno-settings-actions{"
     & "display:block}.xeno-settings-grid{grid-template-columns:1fr}"
     & ".xeno-advanced-left{width:100%}"
     & ".xeno-resettling-grid{grid-template-columns:1fr}}"
     & "</style>");

   --  The bar across the top, rendered once.  There used to be two of
   --  these, one here and one inside the settings page, and they had
   --  already drifted: same links, different markup, and a change to
   --  one was a change the other did not get.
   function Top_Nav
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      Active : String) return String
   is
      UID   : constant String := HTML_String (To_String (User.UID));
      Host  : constant String := HTML_String (To_String (Config.Host));
      Actor : constant String := HTML_String (To_String (User.Actor));
      More_Active : constant Boolean :=
        Active in "bookmarks" | "admirations" | "drafts" | "scheduled"
          | "pinned" | "follow-requests"
          | "followed-tags" | "tag" | "lists" | "list" | "search";
      pragma Unreferenced (UID, Host);
   begin
      return "<header id=""xeno-nav"" class=""xeno-top xeno-block"">"
         & "<div class=""xeno-top-bar"">"
         & "<nav class=""ui inverted secondary menu xeno-nav-left"">"
         --  ui.js puts the caret in the box; the fragment asks for it when
         --  the box is on another page.
         & "<a class=""item xeno-nav-compose"" title=""New post"""
         & " aria-label=""New post"" href=""" & Actor
         & "/admin#xeno-composer""><i class=""edit outline icon""></i>"
         & "<span class=""xeno-nav-label"">New post</span></a>"
         & "<details class=""xeno-nav-more"
         & (if More_Active then " active" else "")
         & """><summary class=""item"" title=""More"" aria-label=""More"">"
         & "<i class=""ellipsis horizontal icon""></i>"
         & "<span class=""xeno-nav-label"">More</span></summary>"
         & "<div class=""xeno-nav-menu"">"
         & "<a href=""" & Actor & "/admin/search"">"
         & "<i class=""search icon""></i>"
         & "Search</a>"
         & "<a href=""" & Actor & "/admin/bookmarks"">"
         & "<i class=""bookmark outline icon""></i>Bookmarks</a>"
         & "<a href=""" & Actor & "/admin/admirations"">"
         & "<i class=""star outline icon""></i>Admirations</a>"
         & "<a href=""" & Actor & "/admin/drafts"">"
         & "<i class=""file outline icon""></i>Drafts</a>"
         & "<a href=""" & Actor & "/admin/scheduled"">"
         & "<i class=""clock outline icon""></i>Scheduled posts</a>"
         & "<a href=""" & Actor & "/admin/pinned"">"
         & "<i class=""thumbtack icon""></i>Pinned posts</a>"
         & "<a href=""" & Actor & "/admin/follow-requests"">"
         & "<i class=""user plus icon""></i>Follow requests</a>"
         & "<a href=""" & Actor & "/admin/followed-tags"">"
         & "<i class=""hashtag icon""></i>Followed hashtags</a>"
         & "<a href=""" & Actor & "/admin/lists"">"
         & "<i class=""list icon""></i>Lists</a>"
         & "</div></details>"
         & "</nav>"
         & "<nav class=""ui inverted secondary menu xeno-nav-center"">"
         & "<a class="""
         & (if Active = "home" then "active " else "")
         & "item xeno-user-item"" href="""
         & Actor
         & "/admin""><img class=""ui avatar image xeno-nav-avatar"""
         & " alt="""" src=""" & Navigation_Avatar (User) & """>Home"
         & "</a>"
         & "<a class="""
         & (if Active = "notifications" then "active " else "")
         & "item"" title=""Notifications"" aria-label=""Notifications"""
         & " href=""" & Actor
         & "/admin/notifications""><i class=""bell outline icon""></i>"
         & "<span class=""xeno-nav-label"">Notifications</span></a>"
         & "<a class="""
         & (if Active = "federated" then "active " else "")
         & "item"" title=""Federated"" aria-label=""Federated"""
         & " href=""" & Actor
         & "/admin/federated""><i class=""globe icon""></i>"
         & "<span class=""xeno-nav-label"">Federated</span></a>"
         & "<a class="""
         & (if Active = "groups" then "active " else "")
         & "item"" title=""Groups"" aria-label=""Groups"" href=""" & Actor
         & "/admin/groups""><i class=""comments outline icon""></i>"
         & "<span class=""xeno-nav-label"">Groups</span></a>"
         & "<a class=""" & (if Active in "settings" | "advanced" | "people"
            then "active " else "") & "item"" title=""Settings"" aria-label=""Settings"""
         & " href="""
         & Actor
         & "/admin/settings""><i class=""setting icon""></i>"
         & "<span class=""xeno-nav-label"">Settings</span></a>"
         & "</nav>"
         & "<nav class=""ui inverted secondary menu xeno-nav-right"">"
         & "<a class=""item"" title=""Logout"" aria-label=""Logout"""
         & " href=""" & Actor & "/logout"
         & """><i class=""sign out alternate icon""></i>"
         & "<span class=""xeno-nav-label"">Logout</span></a>"
         & "</nav>"
         & "</div>"
         & "</header>";
   end Top_Nav;


   function Admin_Page
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      View   : String := "home";
      Resource : String := "";
      In_Settings : Boolean := False) return Dasyure_HTTP_Response.Data
   is
      UID    : constant String := HTML_String (To_String (User.UID));
      Host   : constant String := HTML_String (To_String (Config.Host));
      Actor  : constant String := HTML_String (To_String (User.Actor));
      Page_View : constant String := HTML_String (View);
      --  The view a client panel asks for is its slug, so which entry
      --  the sidebar marks is not a separate fact to keep in step --
      --  it is the same string, read back through the table.
      Panel_Found : Boolean;
      Sidebar_Panel : Dasyure_UI_Panels.Panel;
      Page_Resource : constant String := HTML_String (Resource);
      Can_Limit : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
      Title : constant String :=
        (if View = "notifications" then "Notifications"
         elsif View = "federated" then "Federated"
         elsif View = "groups" then "Groups"
         elsif View = "people" then "People"
         elsif View = "follow-requests" then "Follow requests"
         elsif View = "bookmarks" then "Bookmarks"
         elsif View = "admirations" then "Admirations"
         elsif View = "drafts" then "Drafts"
         elsif View = "scheduled" then "Scheduled posts"
         elsif View = "pinned" then "Pinned posts"
         elsif View = "followed-tags" then "Followed hashtags"
         elsif View = "discussions" then "Your discussions"
         elsif View = "tag" then "Hashtag"
         elsif View = "lists" or else View = "list" then "Lists"
         elsif View = "search" then "Search"
         elsif View = "status" then "Conversation"
         elsif View = "account" then "Profile"
         else "Home");
   begin
      Dasyure_UI_Panels.Resolve (View, Panel_Found, Sidebar_Panel);
      if not Panel_Found then
         Sidebar_Panel := Dasyure_UI_Panels.Following;
      end if;

      declare
         Page   : Dasyure_Page.Page;
         Result : Dasyure_HTTP_Response.Data;

         procedure Fill
           (Which : Dasyure_Page_Skeletons.Slot;
            Page  : in out Dasyure_Page.Page)
         is
         begin
            case Which is
               when Dasyure_Page_Skeletons.Head =>
                  --  The two settings panels ui.js draws need the emoji
                  --  helpers first; the form pages share the skeleton and
                  --  do not pay for a script they never call.
                  if In_Settings then
                     Dasyure_Page.Add
                       (Page,
                        "<script defer src=""" & Dasyure_Emoji_JS
                        & """></script>");
                  end if;
               when Dasyure_Page_Skeletons.Title =>
                  Dasyure_Page.Add (Page, Title);
               when Dasyure_Page_Skeletons.Uid =>
                  Dasyure_Page.Add (Page, UID);
               when Dasyure_Page_Skeletons.Host =>
                  Dasyure_Page.Add (Page, Host);
               when Dasyure_Page_Skeletons.Ui_Css =>
                  Dasyure_Page.Add (Page, Dasyure_UI_CSS);
               when Dasyure_Page_Skeletons.Emoji_Js =>
                  Dasyure_Page.Add (Page, Dasyure_Emoji_JS);
               when Dasyure_Page_Skeletons.Ui_Js =>
                  Dasyure_Page.Add (Page, Asset ("ui.js"));
               when Dasyure_Page_Skeletons.Pwa_Head =>
                  Dasyure_Page.Add (Page, PWA_Head);
               when Dasyure_Page_Skeletons.Style =>
                  if In_Settings then
                     Dasyure_Page.Add (Page, Admin_Styles);
                  end if;
               when Dasyure_Page_Skeletons.Nav =>
                  Dasyure_Page.Add
                    (Page,
                     Top_Nav
                       (User, Config,
                        (if In_Settings then "settings" else View)));
               when Dasyure_Page_Skeletons.Extra =>
                  null;
               when Dasyure_Page_Skeletons.Composer =>
                  --  Only the home view composes, so only the home view
                  --  carries the block ui.js fills with the composer.
                  if View = "home" and then not In_Settings then
                     Dasyure_Page.Add
                       (Page,
                        "<section id=""xeno-composer"""
                        & " class=""xeno-block""></section>");
                  end if;
               when Dasyure_Page_Skeletons.Page_Body =>
                  --  The measure lives inside the block, on the wrapper
                  --  ui.js draws into, so a skin moves the block and does
                  --  not fight a width the block carries itself.
                  declare
                     Attributes : constant String :=
                       " data-view=""" & Page_View & """"
                       & " data-resource=""" & Page_Resource & """"
                       & " data-actor=""" & Actor & """"
                       & " data-uid=""" & UID & """"
                       & " data-host=""" & Host & """"
                       & " data-can-limit="""
                       & (if Can_Limit then "true" else "false")
                       & """";
                  begin
                     if In_Settings then
                        Dasyure_Page.Add
                          (Page,
                           "<main id=""xeno-app"""
                           & " class=""xeno-shell xeno-main"""
                           & Attributes
                           & "><div class=""ui active centered"
                           & " inline loader""></div></main>");
                     else
                        Dasyure_Page.Add
                          (Page,
                           "<main id=""xeno-app"""
                           & " class=""xeno-main xeno-block"""
                           & Attributes
                           & "><div id=""xeno-view"" class=""xeno-shell"">"
                           & "<div class=""ui active centered"
                           & " inline loader""></div></div></main>");
                     end if;
                  end;
               when Dasyure_Page_Skeletons.Self =>
                  --  A profile view already shows the account it is about,
                  --  so the card beside it would be the same card twice.
                  if not In_Settings and then View /= "account" then
                     Dasyure_Page.Add
                       (Page,
                        "<aside id=""xeno-self"" class=""xeno-block"""
                        & " aria-live=""polite""></aside>");
                  end if;
               when Dasyure_Page_Skeletons.People =>
                  if View = "people" then
                     Dasyure_Page.Add
                       (Page,
                        "<section id=""xeno-people-blocklists"""
                        & " class=""xeno-shell xeno-people-blocklists"""
                        & " xeno-block"" aria-label=""Followed groups"">");
                     Dasyure_Page.Add
                       (Page, Followed_Groups_Card (Config, User));
                     Dasyure_Page.Add (Page, "</section>");
                  end if;
               when Dasyure_Page_Skeletons.Sidebar =>
                  Dasyure_Page.Add
                    (Page, Settings_Sidebar (User, Config, Sidebar_Panel));
            end case;
         end Fill;

         package Emit is
           new Dasyure_Page_Skeletons.Emit (Fill => Fill);
      begin
         if In_Settings then
            Emit.App_Settings (Page);
         else
            Emit.App_Shell (Page);
         end if;
         Result := Dasyure_Page.Respond (Page, "text/html; charset=utf-8");
         Dasyure_Auth.Set_UI_Session (Result, User, Config);
         return Result;
      end;
   end Admin_Page;

   function Authored_Post_Count (User : Dasyure_Storage.User) return Natural is
      Target : constant Dasyure_Local_Delivery.Delivery_Target :=
        Dasyure_Local_Delivery.User_Target
          (User, Dasyure_Local_Delivery.Authored_Timeline);
      Count : Natural := 0;
      Status : Dasyure_Local_Delivery.Live_Count_Status;
   begin
      Dasyure_Local_Delivery.Live_Count (Target, Count, Status);
      if Status = Dasyure_Local_Delivery.Live_Count_Read then
         return Count;
      end if;

      Dasyure_Log.Debug_XULF
        (Context => "ui.profile-count",
         Event   => "unavailable",
         Reason  => "authored-live-count-unavailable",
         File    => "src/ui/dasyure_ui.adb",
         Line    => 1,
         Site    => "xulf-d0c3aff7-1b67-4e51-a57b-82d6825eae25",
         Extra   =>
           Dasyure_Log.Field ("uid", To_String (User.UID))
           & Dasyure_Log.Field
               ("live-count-status",
                Dasyure_Local_Delivery.Live_Count_Status'Image (Status))
           & Dasyure_Log.Field ("retry", "true"),
         Required_Fields => "uid,live-count-status,retry");
      return 0;
   exception
      when Error : others =>
         Dasyure_Log.Debug_XULF
           (Context => "ui.profile-count",
            Event   => "failed",
            Reason  => "authored-live-count-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Site    => "xulf-135317ce-5632-4dcc-a55a-60e81b738df8",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                  ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "uid,error,retry");
         return 0;
   end Authored_Post_Count;

   function Public_Profile_Card_HTML
     (User       : Dasyure_Storage.User;
      Config     : Dasyure_Server_Config.Server_Config;
      Viewer_UID : String) return String
   is
      JSON : constant Dasyure_JSON.Value := User_Config (User);
      UID  : constant String := HTML_String (To_String (User.UID));
      Host : constant String := HTML_String (To_String (Config.Host));
      Card_Emojis : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Field
          (Dasyure_Status_Projection.Tag_Fields
             (Dasyure_JSON.Read (Dasyure_Actor.Actor_JSON (User, Config))),
           "emojis");
      Name : constant String :=
        Emoji_HTML (HTML_String (String_Field (JSON, "name", UID)), Card_Emojis);
      Bio  : constant String :=
        Emoji_HTML (Bio_HTML (String_Field (JSON, "bio")), Card_Emojis);
      Raw_Avatar : constant String := String_Field (JSON, "avatar");
      Avatar : constant String := HTML_String
        (if Raw_Avatar /= ""
         then Raw_Avatar
         else "/static/dasyure/default-icon.png");
      Header : constant String := HTML_String (String_Field (JSON, "header"));
      Metadata : constant String :=
        Public_Metadata_HTML (String_Field (JSON, "metadata"));
      Real_Followers : constant Natural :=
        JSON_File_Count
          (Ada.Directories.Compose
             (To_String (User.Basedir), "followers"));
      Real_Following : constant Natural :=
        JSON_File_Count
          (Ada.Directories.Compose
             (To_String (User.Basedir), "following"));
      Real_Posts : constant Natural := Authored_Post_Count (User);
      Visible_Followers : constant Natural :=
        Dasyure_Mental_Health.Visible_Contact_Count
          (Viewer_UID, Real_Followers);
      Visible_Following : constant Natural :=
        Dasyure_Mental_Health.Visible_Contact_Count
          (Viewer_UID, Real_Following);
      Visible_Posts : constant Natural :=
        Dasyure_Mental_Health.Visible_Post_Count
          (Viewer_UID, Real_Posts, Real_Followers, Real_Following);
   begin
      return
        "<article class=""xeno-profile-card"" aria-label=""Public profile"">"
        & "<div class=""xeno-profile-header"""
        & (if Header = ""
           then ""
           else " style=""background-image:url(&quot;" & Header
             & "&quot;)""")
        & "></div><div class=""xeno-profile-body"">"
        & "<img class=""xeno-avatar"" alt="""" src=""" & Avatar & """>"
        & "<h1 class=""ui header xeno-profile-name"">" & Name & "</h1>"
        & "<div class=""xeno-profile-handle"">@" & UID & "@" & Host
        & "</div>"
        & (if Bio = "" then ""
           else "<div class=""xeno-profile-bio"">" & Bio & "</div>")
        & (if Metadata = "" then ""
           else "<dl class=""xeno-profile-fields"
             & " xeno-public-profile-fields"">" & Metadata & "</dl>")
        & "</div><div class=""ui three mini statistics"
        & " xeno-profile-stats"">"
        & "<div class=""statistic""><div class=""value"""
        & " data-profile-count=""posts"">"
        & Dasyure_Number_Format_Helpers.Natural_Image (Visible_Posts)
        & "</div><div class=""label"">Posts</div></div>"
        & "<div class=""statistic""><div class=""value"""
        & " data-profile-count=""followers"">"
        & Dasyure_Number_Format_Helpers.Natural_Image (Visible_Followers)
        & "</div><div class=""label"">Followers</div></div>"
        & "<div class=""statistic""><div class=""value"""
        & " data-profile-count=""following"">"
        & Dasyure_Number_Format_Helpers.Natural_Image (Visible_Following)
        & "</div><div class=""label"">Following</div></div>"
        & "</div></article>";
   end Public_Profile_Card_HTML;

   function Public_Attachments_HTML
     (Object : Dasyure_JSON.Value) return String
   is
      use Dasyure_JSON;
      Value : constant Dasyure_JSON.Value :=
        (if Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Object_Value
         then Dasyure_JSON.Create_Null
         elsif Dasyure_JSON.Has_Field (Object, "media_attachments")
         then Dasyure_JSON.Field (Object, "media_attachments")
         elsif Dasyure_JSON.Has_Field (Object, "attachment")
         then Dasyure_JSON.Field (Object, "attachment")
         else Dasyure_JSON.Create_Null);
      Result : Unbounded_String;

      procedure Append_Attachment (Item : Dasyure_JSON.Value) is
         Raw_URL : constant String := String_Field (Item, "url");
         URL : constant String := HTML_String (Raw_URL);
         Safe_Href : constant Boolean :=
           Raw_URL /= ""
           and then Dasyure_String_Helpers.Is_Safe_Href_Scheme (Raw_URL);
         Kind : constant String := String_Field (Item, "type");
         Media : constant String :=
           String_Field
             (Item,
              "mediaType",
              (if Kind = "image" then "image/unknown" else Kind));
         Name : constant String :=
           HTML_String
             (String_Field
                (Item,
                 "name",
                 String_Field (Item, "description", "Attachment")));
      begin
         if Dasyure_JSON.Kind (Item) /= Dasyure_JSON.Object_Value or else URL = "" then
            return;
         elsif Starts_With (Media, "image/") then
            if Safe_Href then
               Append
                 (Result,
                  "<a href=""" & URL & """ class=""xeno-public-media"">"
                  & "<img loading=""lazy"" src=""" & URL & """ alt="""
                  & Name & """></a>");
            else
               Append
                 (Result,
                  "<span class=""xeno-public-media"">"
                  & "<img loading=""lazy"" src=""" & URL & """ alt="""
                  & Name & """></span>");
            end if;
         elsif Safe_Href then
            Append
              (Result,
               "<a href=""" & URL & """ class=""ui basic button"">"
               & Name & "</a>");
         else
            Append
              (Result,
               "<span class=""ui basic button"">" & Name & "</span>");
         end if;
      end Append_Attachment;
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
         declare
            Items : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
         begin
            for Index in 1 .. Length (Items) loop
               Append_Attachment (Get (Items, Index));
            end loop;
         end;
      elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
         Append_Attachment (Value);
      end if;
      if Result = Null_Unbounded_String then
         return "";
      end if;
      return "<div class=""xeno-public-media-grid"">" & To_String (Result)
        & "</div>";
   exception
      when others =>
         return "";
   end Public_Attachments_HTML;

   function Is_Public_Object
     (Object : Dasyure_JSON.Value) return Boolean
   is
      use Dasyure_JSON;
      Public : constant String :=
        "https://www.w3.org/ns/activitystreams#Public";

      function Contains (Name : String) return Boolean is
         Value : constant Dasyure_JSON.Value :=
           (if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
             and then Dasyure_JSON.Has_Field
             (Object, Name)
            then Dasyure_JSON.Get (Object, Name) else Dasyure_JSON.Create_Null);
      begin
         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            return String'(Dasyure_JSON.Get (Value)) = Public;
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
            declare
               Items : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
            begin
               for Index in 1 .. Length (Items) loop
                  if Dasyure_JSON.Kind (Get (Items, Index)) = Dasyure_JSON.String_Value
                    and then String'(Dasyure_JSON.Get (Get (Items, Index))) = Public
                  then
                     return True;
                  end if;
               end loop;
            end;
         end if;
         return False;
      end Contains;
   begin
      return Contains ("to") or else Contains ("cc");
   exception
      when others =>
         return False;
   end Is_Public_Object;

   function Public_Status_HTML
     (User       : Dasyure_Storage.User;
      Config     : Dasyure_Server_Config.Server_Config;
      Object     : Dasyure_JSON.Value;
      Viewer_UID : String;
      Full       : Boolean) return String
   is
      use Dasyure_JSON;
      function Icon_URL (Actor : Dasyure_JSON.Value) return String is
         Icon : constant Dasyure_JSON.Value :=
           (if Dasyure_JSON.Kind (Actor) = Dasyure_JSON.Object_Value
             and then Dasyure_JSON.Has_Field
             (Actor, "icon")
            then Dasyure_JSON.Field (Actor, "icon") else Dasyure_JSON.Create_Null);
      begin
         return String_Field (Icon, "url");
      end Icon_URL;

      Account : constant Dasyure_JSON.Value :=
        (if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
           and then Dasyure_JSON.Has_Field (Object, "account")
         then Dasyure_JSON.Field (Object, "account")
         else Dasyure_JSON.Create_Null);
      Is_Projection : constant Boolean := Dasyure_JSON.Kind (Account) = Dasyure_JSON.Object_Value;
      JSON : constant Dasyure_JSON.Value :=
        (if Is_Projection then Dasyure_JSON.Create_Null else User_Config (User));
      ID   : constant String := String_Field (Object, "id");
      Atto : constant String :=
        (if Is_Projection
         then String_Field
           (Account, "url", String_Field (Account, "uri"))
         else String_Field
           (Object, "attributedTo", String_Field (Object, "actor")));
      Is_Owner : constant Boolean := Atto = To_String (User.Actor);
      Actor_Profile : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Actor_Found : constant Boolean :=
        not Is_Projection
        and then not Is_Owner
        and then Atto /= ""
        and then Dasyure_Storage.Get_Object (Config, Atto, Actor_Profile);
      URL  : constant String := HTML_String
        (if Is_Projection
         then String_Field (Object, "url", ID)
         else ID);
      Name : constant String := HTML_String
        (if Is_Projection
         then String_Field
           (Account,
            "display_name",
            String_Field (Account, "username", Atto))
         elsif Is_Owner
         then String_Field (JSON, "name", To_String (User.UID))
         elsif Actor_Found
         then String_Field
           (Actor_Profile, "name", String_Field (Actor_Profile, "preferredUsername", Atto))
         else Atto);
      Avatar : constant String := HTML_String
        (if Is_Projection and then String_Field (Account, "avatar") /= ""
         then String_Field (Account, "avatar")
         elsif Is_Owner and then String_Field (JSON, "avatar") /= ""
         then String_Field (JSON, "avatar")
         elsif Actor_Found and then Icon_URL (Actor_Profile) /= ""
         then Icon_URL (Actor_Profile)
         else "/static/dasyure/default-icon.png");
      Author_Link : constant String := HTML_String
        (if Is_Projection
         then String_Field (Account, "url", Atto)
         elsif Is_Owner
         then "/" & To_String (User.UID)
         else Atto);
      Author_Acct : constant String := HTML_String
        (if Is_Projection
         then "@" & String_Field (Account, "acct", Atto)
         elsif Is_Owner
         then "@" & To_String (User.UID) & "@" & To_String (Config.Host)
         elsif Actor_Found
         then "@" & String_Field (Actor_Profile, "preferredUsername", Atto)
         else Atto);
      Content : constant String := String_Field (Object, "content");
      Sanitized_Content : constant String :=
        (if Content'Length
           <= Dasyure_Html_Sanitizer_Helpers.Max_Sanitize_Input_Length
           and then Content'Last <= Natural'Last - 4096
         then Dasyure_Html_Sanitizer_Helpers.Sanitize_Content (Content)
         else HTML_String (Dasyure_Escaping_Helpers.Strip_HTML (Content)));
      Summary : constant String := HTML_String
        (if Is_Projection
         then String_Field (Object, "spoiler_text")
         else String_Field (Object, "summary"));
      Published : constant String := HTML_String
        (if Is_Projection
         then String_Field (Object, "created_at")
         else String_Field (Object, "published"));
      Viewer_Base : constant String :=
        (if Viewer_UID = "" then "" else "/" & HTML_String (Viewer_UID));
      Conversation : constant String :=
        Viewer_Base & "/admin/status/" & GNAT.MD5.Digest (ID);
      Encoded_ID : constant String :=
        Dasyure_Escaping_Helpers.URL_Query_Encode (ID);
      Actions : constant String :=
        (if Viewer_UID = "" then ""
         else "<div class=""xeno-actions xeno-public-actions"">"
           & "<a class=""ui basic compact button"" href=""" & Conversation
           & """><i class=""reply icon""></i>Reply</a>"
           & "<a class=""ui basic compact button"" href=""" & Viewer_Base
           & "/authorize_interaction?action=Like&amp;id=" & Encoded_ID
           & """><i class=""star outline icon""></i>Like</a>"
           & "<a class=""ui basic compact button"" href=""" & Viewer_Base
           & "/authorize_interaction?action=Boost&amp;id=" & Encoded_ID
           & """><i class=""retweet icon""></i>Reblog</a></div>");
      Status_Emojis : constant Dasyure_JSON.Value :=
        (if Is_Projection
         then Dasyure_JSON.Field (Object, "emojis")
         else Dasyure_JSON.Field
           (Dasyure_Status_Projection.Tag_Fields (Object), "emojis"));
      Author_Emojis : constant Dasyure_JSON.Value :=
        (if Is_Projection
         then Dasyure_JSON.Field (Account, "emojis")
         elsif Actor_Found
         then Dasyure_JSON.Field
           (Dasyure_Status_Projection.Tag_Fields (Actor_Profile), "emojis")
         elsif Is_Owner
         then Dasyure_JSON.Field
           (Dasyure_Status_Projection.Tag_Fields
              (Dasyure_JSON.Read
                 (Dasyure_Actor.Actor_JSON (User, Config))),
            "emojis")
         else Dasyure_JSON.Create_Array);
      Name_HTML : constant String := Emoji_HTML (Name, Author_Emojis);
      Status_Body : constant String :=
        (if Summary = "" then Emoji_HTML (Sanitized_Content, Status_Emojis)
         else "<details><summary>" & Emoji_HTML (Summary, Status_Emojis)
           & "</summary><div>"
           & Emoji_HTML (Sanitized_Content, Status_Emojis)
           & "</div></details>");
   begin
      return
        "<article class=""xeno-status xeno-public-post-status"" data-object-id="""
        & HTML_String (ID) & """>"
        & "<header class=""xeno-status-header""><a class=""xeno-author"""
        & " href=""" & Author_Link & """>"
        & "<img class=""xeno-avatar"" alt="""" src=""" & Avatar & """></a>"
        & "<a class=""xeno-author"" href=""" & Author_Link & """><span"
        & " class=""xeno-display-name"">" & Name_HTML & "</span><span"
        & " class=""xeno-acct"">" & Author_Acct & "</span></a>"
        & "<a class=""xeno-time"" href=""" & URL & """ title="""
        & Published & """>" & Published & "</a></header>"
        & "<div class=""xeno-content"">" & Status_Body & "</div>"
        & Public_Attachments_HTML (Object)
        & (if Full then Actions else "")
        & "</article>";
   end Public_Status_HTML;

   --  One post, with the conversation under it, for anybody.
   --
   --  Every note this instance publishes declares its own address as
   --  the url a reader should open, and that address answered 404 to
   --  every browser -- the whole path was ActivityPub only.  So each
   --  post advertised a link that died on arrival, for us and for
   --  anyone following it from another instance.
   --
   --  Public means public here: a post that is not addressed to the
   --  world is not shown, replies are filtered the same way, and
   --  anything from a blocked instance stays out.  The same three
   --  tests the blog page already applies to its own replies.
   function Public_Status_Page
     (User       : Dasyure_Storage.User;
      Config     : Dasyure_Server_Config.Server_Config;
      Post_ID    : String;
      Viewer_UID : String := "") return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      UID   : constant String := HTML_String (To_String (User.UID));
      Host  : constant String := HTML_String (To_String (Config.Host));
      Actor : constant String := HTML_String (To_String (User.Actor));
      Object : Dasyure_JSON.Value;
      Main   : Unbounded_String;
   begin
      if not Dasyure_Storage.Get_Object (Config, Post_ID, Object)
        or else not Is_Public_Object (Object)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF,
            "text/plain");
      end if;

      Append
        (Main,
         Public_Status_HTML (User, Config, Object, Viewer_UID, Full => True));

      declare
         Children : constant Dasyure_JSON.Value :=
           Dasyure_Storage.Object_Children (Config, Post_ID);
      begin
         if Dasyure_JSON.Kind (Children) = Dasyure_JSON.Array_Value then
            declare
               Items : constant Dasyure_JSON.Value :=
                 Dasyure_JSON.Get (Children);
            begin
               for Index in 1 .. Length (Items) loop
                  declare
                     Ref : constant Dasyure_JSON.Value := Get (Items, Index);
                     Reply : Dasyure_JSON.Value;
                  begin
                     if Dasyure_JSON.Kind (Ref) = Dasyure_JSON.String_Value
                       and then Dasyure_Storage.Get_Object
                         (Config, String'(Dasyure_JSON.Get (Ref)), Reply)
                       and then Is_Public_Object (Reply)
                       and then not Dasyure_Storage.Is_Instance_Blocked
                         (Config, String_Field (Reply, "id"))
                     then
                        Append
                          (Main,
                           Public_Status_HTML
                             (User, Config, Reply, Viewer_UID,
                              Full => False));
                     end if;
                  end;
               end loop;
            end;
         end if;
      end;

      declare
         Page : Dasyure_Page.Page;
      begin
         Dasyure_Page.Add
           (Page,
            "<!doctype html><html lang=""en""><head><meta charset=""utf-8"">"
            & "<meta name=""viewport"""
            & " content=""width=device-width, initial-scale=1"">"
            & "<meta name=""generator"" content=""dasyure"">"
            & "<title>Post - @" & UID & "@" & Host & "</title>"
            & "<link rel=""stylesheet"" type=""text/css"""
            & " href=""/static/semantic-ui/semantic.journal.min.css"">"
            & "<link rel=""stylesheet"" type=""text/css"" href="""
            & Dasyure_UI_CSS & """>" & PWA_Head & "</head><body>"
            & "<header class=""xeno-top""><nav class=""ui inverted secondary"
            & " menu xeno-shell""><a class=""item xeno-user-item"" href="""
            & Actor & """><img class=""ui avatar image xeno-nav-avatar"""
            & " alt="""" src=""" & Navigation_Avatar (User) & """>Home"
            & "</a><div class=""right menu""><a class=""item"""
            & " href=""/"
            & (if Viewer_UID = "" then UID else HTML_String (Viewer_UID))
            & "/admin"">"
            & (if Viewer_UID = "" then "Login" else "Home")
            & "</a></div></nav></header>"
            & "<main class=""xeno-shell xeno-main xeno-public-post"">");
         Dasyure_Page.Add
           (Page, Public_Profile_Card_HTML (User, Config, Viewer_UID));
         Dasyure_Page.Add
           (Page, "<section class=""xeno-feed xeno-public-post-feed"">");
         Dasyure_Page.Add (Page, Main);
         Dasyure_Page.Add
           (Page, "</section></main></body></html>");
         return Dasyure_Page.Respond (Page, "text/html; charset=utf-8");
      end;
   exception
      when others =>
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF,
            "text/plain");
   end Public_Status_Page;

   function Public_Page
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      Viewer_UID : String := "") return Dasyure_HTTP_Response.Data
   is
      JSON   : constant Dasyure_JSON.Value := User_Config (User);
      UID    : constant String := HTML_String (To_String (User.UID));
      Host   : constant String := HTML_String (To_String (Config.Host));
      Actor  : constant String := HTML_String (To_String (User.Actor));
      Profile_Emojis : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Field
          (Dasyure_Status_Projection.Tag_Fields
             (Dasyure_JSON.Read (Dasyure_Actor.Actor_JSON (User, Config))),
           "emojis");
      Name   : constant String :=
        Emoji_HTML (HTML_String (String_Field (JSON, "name", UID)), Profile_Emojis);
      Bio    : constant String :=
        Emoji_HTML (Bio_HTML (String_Field (JSON, "bio")), Profile_Emojis);
      Raw_Avatar : constant String := String_Field (JSON, "avatar");
      Avatar : constant String :=
        HTML_String
          (if Raw_Avatar /= ""
           then Raw_Avatar
           else "/static/dasyure/default-icon.png");
      Header : constant String := HTML_String (String_Field (JSON, "header"));
      Metadata : constant String :=
        Public_Metadata_HTML (String_Field (JSON, "metadata"));
      Real_Followers : constant Natural :=
        JSON_File_Count
          (Ada.Directories.Compose
             (To_String (User.Basedir), "followers"));
      Real_Following : constant Natural :=
        JSON_File_Count
          (Ada.Directories.Compose
             (To_String (User.Basedir), "following"));
      Real_Posts : constant Natural := Authored_Post_Count (User);
      Visible_Followers : constant Natural :=
        Dasyure_Mental_Health.Visible_Contact_Count
          (Viewer_UID => Viewer_UID, Real_Count => Real_Followers);
      Visible_Following : constant Natural :=
        Dasyure_Mental_Health.Visible_Contact_Count
          (Viewer_UID => Viewer_UID, Real_Count => Real_Following);
      Visible_Posts : constant Natural :=
        Dasyure_Mental_Health.Visible_Post_Count
          (Viewer_UID      => Viewer_UID,
           Real_Count      => Real_Posts,
           Followers_Count => Real_Followers,
           Following_Count => Real_Following);
      Followers_Image : constant String :=
        Dasyure_Number_Format_Helpers.Natural_Image (Visible_Followers);
      Following_Image : constant String :=
        Dasyure_Number_Format_Helpers.Natural_Image (Visible_Following);
      Posts_Image : constant String :=
        Dasyure_Number_Format_Helpers.Natural_Image (Visible_Posts);
   begin
      Dasyure_Log.Debug_XULF
        (Context => "ui.public-profile",
         Event   => "rendered",
         Reason  =>
           (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
            then "authenticated-real-metrics"
            else "anonymous-synthetic-metrics"),
         File    => "src/ui/dasyure_ui.adb",
         Line    => 1,
         Site    => "xulf-0c651cd1-d72d-4f3f-9938-13ad58c7f8be",
         Extra   =>
           Dasyure_Log.Field ("uid", To_String (User.UID))
           & Dasyure_Log.Field ("actor", To_String (User.Actor))
           & Dasyure_Log.Field
               ("viewer_uid", (if Viewer_UID = "" then "n/a" else Viewer_UID))
           & Dasyure_Log.Field
               ("metric_visibility",
                (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
                 then "real" else "synthetic"))
           & Dasyure_Log.Field ("identity_visibility", "hidden")
           & Dasyure_Log.Field
               ("visible_followers_count", Followers_Image)
           & Dasyure_Log.Field
               ("visible_following_count", Following_Image)
           & Dasyure_Log.Field ("visible_statuses_count", Posts_Image)
           & Dasyure_Log.Field
               ("avatar_present", Boolean'Image (Raw_Avatar /= ""))
           & Dasyure_Log.Field
               ("header_present", Boolean'Image (Header /= ""))
           & Dasyure_Log.Field
               ("bio_present", Boolean'Image (Bio /= ""))
           & Dasyure_Log.Field
               ("metadata_present", Boolean'Image (Metadata /= ""))
           & Dasyure_Log.Field ("posts_rendered", "false"),
         Required_Fields =>
           "uid,actor,viewer_uid,metric_visibility,identity_visibility,"
           & "visible_followers_count,visible_following_count,"
           & "visible_statuses_count,avatar_present,header_present,"
           & "bio_present,metadata_present,posts_rendered");

      declare
         Page : Dasyure_Page.Page;
      begin
         Dasyure_Page.Add
           (Page,
            "<!doctype html><html lang=""en""><head>"
            & "<meta charset=""utf-8""><meta name=""viewport"""
            & " content=""width=device-width, initial-scale=1"">"
            & "<meta name=""generator"" content=""dasyure"">"
            & "<link rel=""alternate"" type=""application/activity+json"""
            & " href=""" & Actor & """>"
            & "<title>" & Name & " - @" & UID & "@" & Host & "</title>"
            & "<link rel=""stylesheet"" type=""text/css"""
            & " href=""/static/semantic-ui/semantic.journal.min.css"">"
            & "<link rel=""stylesheet"" type=""text/css"""
            & " href=""" & Dasyure_UI_CSS & """>"
            & "<style>"
            & "body{margin:0;background:#fff;color:#111;}"
            & ".xeno-top{background:#000;color:#fff;}"
            & ".xeno-top .item{color:#fff!important;font-weight:700!important;}"
            & ".xeno-user-item{display:flex!important;align-items:center;}"
            & ".xeno-shell{max-width:980px;margin:0 auto;padding:1rem;}"
            & ".xeno-main{padding-top:1.5rem;padding-bottom:3rem;}"
            & ".xeno-profile-card{max-width:720px;margin:0 auto;"
            & "border:1px solid #d9d9d9;border-radius:.65rem;"
            & "overflow:hidden;background:#fff;}"
            & ".xeno-profile-header{height:15rem;"
            & "background:linear-gradient(135deg,#303030,#777);"
            & "background-position:center;background-size:cover;}"
            & ".xeno-profile-body{position:relative;padding:4.6rem 2rem 1.6rem;}"
            & ".xeno-avatar{position:absolute;top:-4rem;left:2rem;width:8rem;"
            & "height:8rem;object-fit:cover;border-radius:50%;background:#eee;"
            & "border:.35rem solid #fff;}"
            & ".xeno-profile-name{margin:0!important;}"
            & ".xeno-profile-handle{color:#666;margin-top:.2rem;}"
            & ".xeno-profile-bio{white-space:pre-wrap;margin:1.35rem 0;}"
            & ".xeno-public-profile-fields{display:grid;"
            & "grid-template-columns:minmax(8rem,.35fr) minmax(0,1fr);"
            & "margin:1.2rem 0 0;border-top:1px solid #eee;}"
            & ".xeno-public-profile-fields dt,.xeno-public-profile-fields dd{"
            & "margin:0;padding:.65rem 0;border-bottom:1px solid #eee;"
            & "overflow-wrap:anywhere;}"
            & ".xeno-public-profile-fields dt{font-weight:700;"
            & "padding-right:1rem;}"
            & ".xeno-profile-stats{display:grid!important;"
            & "grid-template-columns:repeat(3,minmax(0,1fr));gap:.25rem;"
            & "margin:0!important;padding:.75rem .5rem;"
            & "border-top:1px solid #ddd!important;}"
            & ".xeno-profile-stats .statistic{display:block!important;"
            & "min-width:0!important;width:auto!important;margin:0!important;}"
            & ".xeno-profile-stats .value{font-size:1rem!important;"
            & "line-height:1.1!important;white-space:nowrap;}"
            & ".xeno-profile-stats .label{font-size:.68rem!important;"
            & "line-height:1.2!important;white-space:nowrap;}"
            & "@media(max-width:600px){.xeno-profile-header{height:10rem;}"
            & ".xeno-profile-body{padding:4rem 1.2rem 1.3rem;}"
            & ".xeno-avatar{left:1.2rem;width:7rem;height:7rem;top:-3.5rem;}"
            & ".xeno-public-profile-fields{grid-template-columns:1fr;}"
            & ".xeno-public-profile-fields dt{padding-bottom:.15rem;"
            & "border-bottom:0;}"
            & ".xeno-public-profile-fields dd{padding-top:.15rem;}}"
            & "</style>" & PWA_Head & "</head><body>"
            & "<header class=""xeno-top""><nav class=""ui inverted secondary"
            & " menu xeno-shell"">"
            & "<a class=""active item xeno-user-item"" href=""" & Actor & """>"
            & "<img class=""ui avatar image xeno-nav-avatar"" alt="""""
            & " src=""" & Navigation_Avatar (User) & """>Home</a>"
            & "<div class=""right menu""><a class=""item"" href=""/"
            & (if Viewer_UID = "" then UID else HTML_String (Viewer_UID))
            & "/admin"">" & (if Viewer_UID = "" then "Login" else "Home")
            & "</a></div>"
            & "</nav></header>"
            & "<main class=""xeno-shell xeno-main"">"
            & "<article class=""xeno-profile-card"""
            & " aria-label=""Public profile"">"
            & "<div class=""xeno-profile-header""");
         if Header /= "" then
            Dasyure_Page.Add
              (Page,
               " style=""background-image:url(&quot;" & Header & "&quot;)""");
         end if;
         Dasyure_Page.Add
           (Page,
            "></div>"
            & "<div class=""xeno-profile-body"">"
            & "<img class=""xeno-avatar"" alt="""" src=""" & Avatar & """>"
            & "<h1 class=""ui header xeno-profile-name"">" & Name & "</h1>"
            & "<div class=""xeno-profile-handle"">@" & UID & "@" & Host
            & "</div>");
         if Bio /= "" then
            Dasyure_Page.Add
              (Page, "<div class=""xeno-profile-bio"">" & Bio & "</div>");
         end if;
         if Metadata /= "" then
            Dasyure_Page.Add
              (Page,
               "<dl class=""xeno-profile-fields"
               & " xeno-public-profile-fields"">");
            Dasyure_Page.Add (Page, Metadata);
            Dasyure_Page.Add (Page, "</dl>");
         end if;
         Dasyure_Page.Add
           (Page,
            "</div>"
            & "<div class=""ui three mini statistics xeno-profile-stats"">"
            & "<div class=""statistic""><div class=""value"""
            & " data-profile-count=""posts"">" & Posts_Image
            & "</div><div class=""label"">Posts</div></div>"
            & "<div class=""statistic""><div class=""value"""
            & " data-profile-count=""followers"">" & Followers_Image
            & "</div><div class=""label"">Followers</div></div>"
            & "<div class=""statistic""><div class=""value"""
            & " data-profile-count=""following"">" & Following_Image
            & "</div><div class=""label"">Following</div></div>"
            & "</div></article>"
            & "</main></body></html>");
         return Dasyure_Page.Respond (Page, "text/html; charset=utf-8");
      end;
   end Public_Page;

   --  One page of the settings family.  The head, the bar and the admin
   --  layout come from the settings skeleton; each page hands over its own
   --  title, the markup only it needs in the head, its panel and the content
   --  that sits inside the main element.  Nine copies of this shape had
   --  already drifted apart once, which is what the skeleton is for.
   generic
      with procedure Content (Page : in out Dasyure_Page.Page);
   function Settings_Frame
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      Panel  : Dasyure_UI_Panels.Panel;
      Title  : String;
      Extra  : String) return Dasyure_HTTP_Response.Data;

   function Settings_Frame
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      Panel  : Dasyure_UI_Panels.Panel;
      Title  : String;
      Extra  : String) return Dasyure_HTTP_Response.Data
   is
      UID  : constant String := HTML_String (To_String (User.UID));
      Host : constant String := HTML_String (To_String (Config.Host));
   begin
      declare
         Page : Dasyure_Page.Page;

         procedure Fill
           (Which : Dasyure_Page_Skeletons.Slot;
            Page  : in out Dasyure_Page.Page)
         is
         begin
            case Which is
               when Dasyure_Page_Skeletons.Head
                  | Dasyure_Page_Skeletons.Composer
                  | Dasyure_Page_Skeletons.Self
                  | Dasyure_Page_Skeletons.People =>
                  null;
               when Dasyure_Page_Skeletons.Title =>
                  Dasyure_Page.Add (Page, Title);
               when Dasyure_Page_Skeletons.Uid =>
                  Dasyure_Page.Add (Page, UID);
               when Dasyure_Page_Skeletons.Host =>
                  Dasyure_Page.Add (Page, Host);
               when Dasyure_Page_Skeletons.Ui_Css =>
                  Dasyure_Page.Add (Page, Dasyure_UI_CSS);
               when Dasyure_Page_Skeletons.Emoji_Js =>
                  Dasyure_Page.Add (Page, Dasyure_Emoji_JS);
               when Dasyure_Page_Skeletons.Ui_Js =>
                  --  These pages are served by their own script, not ui.js.
                  Dasyure_Page.Add (Page, Asset ("settings.js"));
               when Dasyure_Page_Skeletons.Pwa_Head =>
                  Dasyure_Page.Add (Page, PWA_Head);
               when Dasyure_Page_Skeletons.Style =>
                  Dasyure_Page.Add (Page, Admin_Styles);
               when Dasyure_Page_Skeletons.Extra =>
                  Dasyure_Page.Add (Page, Extra);
               when Dasyure_Page_Skeletons.Nav =>
                  Dasyure_Page.Add (Page, Top_Nav (User, Config, "settings"));
               when Dasyure_Page_Skeletons.Sidebar =>
                  Dasyure_Page.Add
                    (Page, Settings_Sidebar (User, Config, Panel));
               when Dasyure_Page_Skeletons.Page_Body =>
                  Dasyure_Page.Add
                    (Page,
                     "<main id=""xeno-app"" class=""xeno-shell xeno-main"">");
                  Content (Page);
                  Dasyure_Page.Add (Page, "</main>");
            end case;
         end Fill;

         package Emit is new Dasyure_Page_Skeletons.Emit (Fill => Fill);
      begin
         Emit.App_Settings (Page);
         declare
            Result : Dasyure_HTTP_Response.Data :=
              Dasyure_Page.Respond (Page, "text/html; charset=utf-8");
         begin
            Dasyure_Auth.Set_UI_Session (Result, User, Config);
            return Result;
         end;
      end;
   end Settings_Frame;

   function Stats_Page
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      UID  : constant String := HTML_String (To_String (User.UID));
      Host : constant String := HTML_String (To_String (Config.Host));
   begin
      if not Dasyure_Instance_Health_Helpers.Is_Instance_Admin
        (To_String (User.UID), To_String (Config.Admin_Account))
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF,
            "text/plain");
      end if;

      --  Built on the heap, a piece at a time (Dasyure_Page).
      declare
         procedure Content (Page : in out Dasyure_Page.Page) is
         begin
            Dasyure_Page.Add
              (Page, "<section class=""ui basic segment xeno-settings"">"
               & "<div class=""xeno-settings-head""><h2 class=""ui header"">"
               & "<i class=""chart bar icon""></i>"
               & "<span class=""content"">Stats<div class=""sub header"">"
               & Host & "</div></span></h2></div>");
            Dasyure_Stats_Report.Add_Body_HTML (Config, Page);
            Dasyure_Page.Add (Page, "</section>");
         end Content;
         function Frame is new Settings_Frame (Content => Content);
      begin
         return Frame
           (User, Config, Dasyure_UI_Panels.Stats,
            "Stats", "<meta http-equiv=""refresh"" content=""60"">");
      end;
   end Stats_Page;

   function Users_Page
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      Notice : String := "") return Dasyure_HTTP_Response.Data
   is
      UID   : constant String := HTML_String (To_String (User.UID));
      Host  : constant String := HTML_String (To_String (Config.Host));
      Actor : constant String := HTML_String (To_String (User.Actor));
      Is_Admin : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
      Rows : Unbounded_String;

      function Is_Feed (Account : String) return Boolean is
         Other : Dasyure_Storage.User;
      begin
         return Dasyure_Storage.Open_User (Config, Account, Other)
           and then Other.Feed;
      end Is_Feed;

      function Leaving (Account : String) return Boolean is
         Other : Dasyure_Storage.User;
      begin
         return Dasyure_Storage.Open_User (Config, Account, Other)
           and then Dasyure_Feeds.Leaving (Other);
      end Leaving;

      procedure Row (Account : String) is
         Safe : constant String := HTML_String (Account);
         --  No button where there is no action: the administrator's
         --  account cannot go, so it is not offered with a field that
         --  looks like it could.
         Self : constant Boolean :=
           Dasyure_Instance_Health_Helpers.Is_Instance_Admin
             (Account, To_String (Config.Admin_Account));
      begin
         if Is_Feed (Account) and then Leaving (Account) then
            return;  --  Deleted already; it waits only for its Deletes.
         end if;
         Append
           (Rows,
            "<div class=""item""><div class=""right floated content"">"
            & (if Self
               then "<span class=""ui basic label"">administrator</span>"
               else "<form method=""post"" action=""" & Actor
                 & "/admin/settings/users"" class=""xeno-user-remove"">"
                 & "<input type=""hidden"" name=""action"" value=""delete"">"
                 & "<input type=""hidden"" name=""uid"" value=""" & Safe
                 & """>"
                 --  The name has to be typed to arm the button: a
                 --  misplaced click cannot take an account with it,
                 --  and there is nothing to undo afterwards.
                 & "<input type=""text"" name=""confirm"" placeholder="""
                 & "type " & Safe & " to confirm"" size=""22"">"
                 & "<button class=""ui small red button"" type=""submit"">"
                 & "Delete</button></form>")
            & "</div>"
            & (if Is_Feed (Account) then "<i class=""rss icon""></i>"
               else "<i class=""user circle icon""></i>")
            & "<div class=""content""><div class=""header"">" & Safe
            & (if Is_Feed (Account)
               then " <span class=""ui mini basic label"">feed</span>" else "")
            & "</div><div class=""description"">@" & Safe & "@" & Host
            & "</div></div></div>");
      end Row;
   begin
      if not Is_Admin then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF,
            "text/plain");
      end if;

      Dasyure_Storage.For_Each_Local_User (Config, Row'Access);

      declare
         procedure Content (Page : in out Dasyure_Page.Page) is
         begin
            Dasyure_Page.Add
              (Page, "<section class=""ui basic segment xeno-settings"">"
               & "<div class=""xeno-settings-head""><h2 class=""ui header"">"
               & "<i class=""users icon""></i><span class=""content"">Users"
               & "<div class=""sub header"">" & Host & "</div></span></h2>"
               & "</div>");
            if Notice /= "" then
               Dasyure_Page.Add
                 (Page,
                  "<div class=""ui message"">" & HTML_String (Notice) & "</div>");
            end if;
            Dasyure_Page.Add
              (Page,
               "<div class=""xeno-settings-panel"">"
               & "<h3 class=""ui dividing header"">"
               & "<i class=""user plus icon""></i>"
               & "<span class=""content"">Add an account</span></h3>"
               & "<form method=""post"" class=""ui form"" action=""" & Actor
               & "/admin/settings/users"">"
               & "<input type=""hidden"" name=""action"" value=""create"">"
               & "<div class=""fields"">"
               & "<div class=""twelve wide field"">"
               & "<input type=""text"" name=""uid"" placeholder=""username"""
               & " required autocomplete=""off""></div>"
               & "<div class=""four wide field"">"
               & "<button class=""ui primary fluid button"" type=""submit"">"
               & "Create</button></div></div>"
               & "<p class=""hint"">The password is generated here and "
               & "shown once.  It is not stored in a form that can be read "
               & "back, so if it is lost it has to be reset.</p>"
               & "</form>"
               & "</div>"
               & "<div class=""xeno-settings-panel"">"
               & "<h3 class=""ui dividing header"">"
               & "<i class=""users icon""></i>"
               & "<span class=""content"">Accounts</span></h3>"
               & "<div class=""ui relaxed divided list"">");
            Dasyure_Page.Add (Page, Rows);
            Dasyure_Page.Add
              (Page,
               "</div>"
               & "<p class=""hint"">Deleting an account tells every "
               & "instance it followed, writes a headstone that keeps the "
               & "name from being reused, and then removes the files.  "
               & "There is no undo and no archive: an account that cannot "
               & "be erased is an account nobody can leave.</p>"
               & "</div>"
               & "</section>");
         end Content;
         function Frame is new Settings_Frame (Content => Content);
      begin
         return Frame
           (User, Config, Dasyure_UI_Panels.Users,
            "Users", "");
      end;
   end Users_Page;

   function Save_Users
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      P : constant Dasyure_HTTP_Parameters.List :=
        Dasyure_HTTP_Request.Parameters (Request);
      Is_Admin : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
      Action  : constant String := Dasyure_HTTP_Parameters.Get (P, "action");
      Target  : constant String := Dasyure_HTTP_Parameters.Get (P, "uid");
      Confirm : constant String :=
        Dasyure_HTTP_Parameters.Get (P, "confirm");
   begin
      if not Is_Admin then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF,
            "text/plain");
      end if;

      if Action = "create" then
         declare
            Password : Dasyure_Storage.Text;
         begin
            if Target = "" then
               return Users_Page (User, Config, "A username is required.");
            end if;
            if Dasyure_Storage.Create_User (Config, Target, Password) then
               --  Shown once, here, and never again: it is not stored in
               --  a form anybody can read back.
               return Users_Page
                 (User, Config,
                  "Created " & Target & ". The password is "
                  & To_String (Password)
                  & " -- write it down now, it cannot be shown again.");
            end if;
            return Users_Page
              (User, Config,
               "Could not create " & Target
               & ". The name may be taken, buried, or not a valid one.");
         end;
      end if;

      if Action = "delete" then
         if Dasyure_Instance_Health_Helpers.Is_Instance_Admin
           (Target, To_String (Config.Admin_Account))
         then
            --  Refused here too, so the answer is a sentence rather
            --  than a failure.  The rule itself lives with the
            --  deletion, where the command line meets it as well.
            return Users_Page
              (User, Config,
               "The administrator's account cannot be deleted. Name a "
               & "different account in the configuration first, and "
               & "this one stops being the one the instance answers to.");
         end if;
         --  The name must be typed back.  Not ceremony: there is no
         --  undo behind this button and nothing to restore from.
         if Confirm /= Target then
            return Users_Page
              (User, Config,
               "Nothing was deleted: the name typed did not match "
               & Target & ".");
         end if;
         declare
            Other : Dasyure_Storage.User;
            Feed  : constant Boolean :=
              Dasyure_Storage.Open_User (Config, Target, Other)
              and then Other.Feed;
         begin
            --  A feed account takes its posts and its followers with it
            --  (doc/feed-actors.md).
            if Feed and then Dasyure_Feeds.Remove (Config, Target) then
               return Users_Page
                 (User, Config,
                  Target & " is gone: its posts are deleted now, and the "
                  & "account itself at the next two readings, once the "
                  & "Deletes are out.");
            elsif not Feed
              and then Dasyure_Queue.Delete_Local_User (Config, Target)
            then
               return Users_Page
                 (User, Config, Target & " is gone, files and all.");
            end if;
         end;
         return Users_Page
           (User, Config,
            "Could not delete " & Target
            & ". Nothing was removed; the log says why.");
      end if;

      return Users_Page (User, Config, "Unknown action.");
   exception
      when others =>
         return Users_Page
           (User, Config, "That did not work; the log says why.");
   end Save_Users;

   --  The two tables of rules: the reader's on remote accounts, and the
   --  instance's on remote instances.  One renderer for both, and the
   --  same menu: an account or an instance is flagged with a flag, and
   --  the numbers are the flag's, set on the Flags page.

   function Policy_Number (N : Natural) return String is
     (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));

   --  When a row was purged, in UTC, from its seconds since 1970.
   function Policy_Purged_Date (Seconds : Natural) return String is
     (Ada.Calendar.Formatting.Image
        (Ada.Calendar."+"
           (Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0),
            Duration (Seconds)))
      & " UTC");

   function Feeds_Page
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      Notice : String := "") return Dasyure_HTTP_Response.Data
   is
      Host   : constant String := HTML_String (To_String (Config.Host));
      Actor  : constant String := HTML_String (To_String (User.Actor));
      Action : constant String := Actor & "/admin/settings/feeds";
      Is_Admin : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
      Now_Settings : constant Dasyure_Feeds.Settings :=
        Dasyure_Feeds.Current_Settings (Config);
      Rows  : Unbounded_String;
      Count : Natural := 0;

      function Number (N : Integer) return String is
        (Ada.Strings.Fixed.Trim (Integer'Image (N), Ada.Strings.Both));

      procedure Row (Account : String) is
         Feed : Dasyure_Storage.User;
      begin
         if not Dasyure_Storage.Open_User (Config, Account, Feed)
           or else not Feed.Feed
           or else Dasyure_Feeds.Leaving (Feed)
         then
            return;
         end if;
         Count := Count + 1;
         declare
            use Dasyure_JSON;
            Info    : constant Dasyure_JSON.Value := Dasyure_Feeds.Info (Feed);
            Safe    : constant String := HTML_String (Account);
            NSFW    : constant Boolean := Boolean_Field (Info, "nsfw");
            Failing : constant Natural := Natural_Field (Info, "failing_since");
            Read_At : constant Natural := Natural_Field (Info, "last_read");
            --  Whether the administrator reading the page follows it: a
            --  feed reaches Home only for those who follow it.
            Followed : constant Boolean :=
              Dasyure_Storage.Is_Following (User, To_String (Feed.Actor));
         begin
            Append
              (Rows,
               "<div class=""item""><div class=""right floated content"">"
               & "<form method=""post"" action=""" & Action & """"
               & " style=""display:inline-block"">"
               & "<input type=""hidden"" name=""action"" value="""
               & (if Followed then "unfollow" else "follow") & """>"
               & "<input type=""hidden"" name=""uid"" value=""" & Safe & """>"
               & "<button class=""ui small " & (if Followed then "" else "primary ")
               & "button"" type=""submit"">"
               & (if Followed then "Unfollow" else "Follow") & "</button></form> "
               & "<form method=""post"" action=""" & Action & """"
               & " style=""display:inline-block"">"
               & "<input type=""hidden"" name=""action"" value=""nsfw"">"
               & "<input type=""hidden"" name=""uid"" value=""" & Safe & """>"
               & "<input type=""hidden"" name=""nsfw"" value="""
               & (if NSFW then "off" else "on") & """>"
               & "<button class=""ui small " & (if NSFW then "orange " else "")
               & "button"" type=""submit"">"
               & (if NSFW then "NSFW: on" else "NSFW: off") & "</button></form>"
               & "</div><i class=""rss icon""></i>"
               & "<div class=""content""><div class=""header"">"
               & "<a href=""/" & Safe & """>"
               & HTML_String (To_String (Feed.Name)) & "</a> "
               & "<span class=""description"">@" & Safe & "@" & Host & "</span>"
               & "</div><div class=""description"">"
               & HTML_String (String_Field (Info, "url")) & "<br>"
               & Number (Natural_Field (Info, "posts")) & " of "
               & Number (Dasyure_Feeds.Max_Posts) & " posts kept; "
               & (if Failing /= 0
                  then "<strong>not read since " & Policy_Purged_Date (Failing)
                       & "</strong>"
                  elsif Read_At /= 0
                  then "last read " & Policy_Purged_Date (Read_At)
                  else "not read yet")
               & "</div></div></div>");
         end;
      end Row;
   begin
      if not Is_Admin then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF,
            "text/plain");
      end if;

      Dasyure_Storage.For_Each_Local_User (Config, Row'Access);

      declare
         procedure Content (Page : in out Dasyure_Page.Page) is
         begin
            Dasyure_Page.Add
              (Page, "<section class=""ui basic segment xeno-settings"">"
               & "<div class=""xeno-settings-head""><h2 class=""ui header"">"
               & "<i class=""rss icon""></i><span class=""content"">Feeds"
               & "<div class=""sub header"">" & Host & "</div></span></h2>"
               & "</div>");
            if Notice /= "" then
               Dasyure_Page.Add
                 (Page,
                  "<div class=""ui message"">" & HTML_String (Notice) & "</div>");
            end if;
            Dasyure_Page.Add
              (Page,
               "<div class=""xeno-settings-panel"">"
               & "<h3 class=""ui dividing header""><i class=""clock icon""></i>"
               & "<span class=""content"">Reading</span></h3>"
               & "<form method=""post"" class=""ui form"" action=""" & Action & """>"
               & "<input type=""hidden"" name=""action"" value=""settings"">"
               & "<div class=""two fields"">"
               & "<div class=""field""><label>Read every feed every (minutes)</label>"
               & "<input type=""number"" name=""minutes"" min="""
               & Number (Dasyure_Feeds.Min_Poll_Minutes) & """ max="""
               & Number (Dasyure_Feeds.Max_Poll_Minutes) & """ value="""
               & Number (Now_Settings.Poll_Minutes) & """></div>"
               & "<div class=""field""><label>New entries one reading may post, "
               & "per feed</label>"
               & "<input type=""number"" name=""entries"" min="""
               & Number (Dasyure_Feeds.Min_New_Entries) & """ max="""
               & Number (Dasyure_Feeds.Max_New_Entries) & """ value="""
               & Number (Now_Settings.New_Entries) & """></div></div>"
               & "<p class=""hint"">A fast feed may have more new entries than "
               & "this at one reading: the newest are posted, the older ones "
               & "are passed over.</p>"
               & "<button class=""ui primary button"" type=""submit"">Save</button>"
               & "</form>"
               & "<form method=""post"" class=""ui form"" action=""" & Action & """>"
               & "<input type=""hidden"" name=""action"" value=""read"">"
               & "<button class=""ui button"" type=""submit"">"
               & "<i class=""sync icon""></i>Read every feed now</button>"
               & "</form></div>"
               & "<div class=""xeno-settings-panel"">"
               & "<h3 class=""ui dividing header""><i class=""plus icon""></i>"
               & "<span class=""content"">Add a feed</span></h3>"
               & "<form method=""post"" class=""ui form"" action=""" & Action & """>"
               & "<input type=""hidden"" name=""action"" value=""add"">"
               & "<div class=""fields"">"
               & "<div class=""twelve wide field"">"
               & "<input type=""url"" name=""url"" placeholder=""https://..."""
               & " required autocomplete=""off""></div>"
               & "<div class=""four wide field"">"
               & "<button class=""ui primary fluid button"" type=""submit"">"
               & "Add</button></div></div>"
               & "<div class=""field""><div class=""ui checkbox"">"
               & "<input type=""checkbox"" name=""nsfw"" id=""feed-nsfw"">"
               & "<label for=""feed-nsfw"">NSFW: its posts are marked sensitive"
               & "</label></div></div>"
               & "<p class=""hint"">The address of the feed, or of a page that "
               & "names one.  The feed becomes an account here that anybody "
               & "may follow, here or elsewhere; its posts are the feed's "
               & "entries, the last " & Number (Dasyure_Feeds.Max_Posts)
               & " kept.  What is in the feed already is not posted.</p>"
               & "</form></div>"
               & "<div class=""xeno-settings-panel"">"
               & "<h3 class=""ui dividing header""><i class=""rss icon""></i>"
               & "<span class=""content"">Feeds here</span></h3>");
            if Count = 0 then
               Dasyure_Page.Add (Page, "<p>None yet.</p>");
            else
               Dasyure_Page.Add
                 (Page, "<div class=""ui relaxed divided list"">");
               Dasyure_Page.Add (Page, Rows);
               Dasyure_Page.Add (Page, "</div>");
            end if;
            Dasyure_Page.Add
              (Page,
               "<p class=""hint"">A feed is deleted on the Users page, like "
               & "any account: its posts go with it, and whoever follows it "
               & "is let go.</p>"
               & "</div>"
               & "</section>");
         end Content;
         function Frame is new Settings_Frame (Content => Content);
      begin
         return Frame
           (User, Config, Dasyure_UI_Panels.Feeds,
            "Feeds", "");
      end;
   end Feeds_Page;

   function Save_Feeds
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      P : constant Dasyure_HTTP_Parameters.List :=
        Dasyure_HTTP_Request.Parameters (Request);
      Is_Admin : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
      Action : constant String := Dasyure_HTTP_Parameters.Get (P, "action");
   begin
      if not Is_Admin then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF,
            "text/plain");
      end if;

      if Action = "settings" then
         declare
            Value : Dasyure_Feeds.Settings;
         begin
            Value.Poll_Minutes :=
              Integer'Value (Dasyure_HTTP_Parameters.Get (P, "minutes"));
            Value.New_Entries :=
              Integer'Value (Dasyure_HTTP_Parameters.Get (P, "entries"));
            if Dasyure_Feeds.Save_Settings (Config, Value) then
               return Feeds_Page (User, Config, "Saved.");
            end if;
            return Feeds_Page (User, Config, "Not saved: a number is out of range.");
         exception
            when Constraint_Error =>
               return Feeds_Page (User, Config, "Not saved: a number is out of range.");
         end;
      elsif Action = "add" then
         declare
            UID, Error : Dasyure_Storage.Text;
         begin
            Dasyure_Feeds.Add
              (Config, Dasyure_HTTP_Parameters.Get (P, "url"),
               Dasyure_HTTP_Parameters.Get (P, "nsfw") in "on" | "true" | "1",
               UID, Error);
            if Length (Error) > 0 then
               return Feeds_Page (User, Config, To_String (Error));
            end if;
            return Feeds_Page
              (User, Config,
               "Added as @" & To_String (UID) & "@" & To_String (Config.Host)
               & ". Follow it to read it in your Home.");
         end;
      elsif Action = "read" then
         if Dasyure_Storage.Enqueue_RSS_Hashtag_Poll (Config) then
            return Feeds_Page
              (User, Config, "Every feed is being read; the posts follow in a moment.");
         end if;
         return Feeds_Page (User, Config, "The reading was not queued; the log says why.");
      elsif Action = "nsfw" then
         if Dasyure_Feeds.Set_NSFW
           (Config, Dasyure_HTTP_Parameters.Get (P, "uid"),
            Dasyure_HTTP_Parameters.Get (P, "nsfw") = "on")
         then
            return Feeds_Page (User, Config, "Saved.");
         end if;
         return Feeds_Page (User, Config, "Not saved; the log says why.");
      elsif Action in "follow" | "unfollow" then
         --  The administrator's own follow, by the path every follow takes.
         declare
            Feed : Dasyure_Storage.User;
         begin
            if not Dasyure_Storage.Open_User
                 (Config, Dasyure_HTTP_Parameters.Get (P, "uid"), Feed)
              or else not Feed.Feed
            then
               return Feeds_Page (User, Config, "No such feed.");
            elsif Action = "follow"
              and then Dasyure_Queue.Follow_Actor
                (Config, User, To_String (Feed.Actor))
            then
               return Feeds_Page
                 (User, Config,
                  "Following @" & To_String (Feed.UID)
                  & ": its new posts come to your Home.");
            elsif Action = "unfollow"
              and then Dasyure_Storage.Is_Following
                (User, To_String (Feed.Actor))
              and then Dasyure_Queue.Unfollow_Actor
                (Config, User, To_String (Feed.Actor))
            then
               return Feeds_Page
                 (User, Config, "No longer following @" & To_String (Feed.UID) & ".");
            end if;
            return Feeds_Page (User, Config, "Not done; the log says why.");
         end;
      end if;
      return Feeds_Page (User, Config, "Unknown action.");
   exception
      when others =>
         return Feeds_Page (User, Config, "That did not work; the log says why.");
   end Save_Feeds;

   --  The menu of the five flags (doc/flags-five-levels.md), by name;
   --  Direct is the first, the one a new row gets.
   function Policy_Level_Menu
     (Current : Dasyure_Policy_Levels.Level; Form : String)
      return String
   is
      Out_HTML : Unbounded_String;
   begin
      Append (Out_HTML, "<select name=""flag""" & Form & ">");
      for L in Dasyure_Policy_Levels.Level loop
         Append
           (Out_HTML,
            "<option value=""" & Dasyure_Policy_Levels.Name (L) & """"
            & (if L = Current then " selected" else "") & ">"
            & Dasyure_Policy_Levels.Name (L) & "</option>");
      end loop;
      Append (Out_HTML, "</select>");
      return To_String (Out_HTML);
   end Policy_Level_Menu;

   function Policy_Table (Base : String; Instance : Boolean) return String is
     (if Instance then Dasyure_Remote_Policy_Rows.Instance_Table (Base)
      else Ada.Directories.Compose (Base, "policy"));

   --  Authorized fetch, Mastodon's Secure Mode: one box, saved on its
   --  own, for the whole instance.
   function Authorized_Fetch_Card
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config) return String
   is
      On : constant Boolean := Dasyure_Server_Config.Authorized_Fetch (Config);
   begin
      return "<h3 class=""ui dividing header"">"
        & "<i class=""lock icon""></i>"
        & "<span class=""content"">Authorized fetch</span></h3>"
        & "<form method=""post"" class=""ui form xeno-authorized-fetch"""
        & " action=""" & HTML_String (To_String (User.Actor))
        & "/admin/settings/"
        & Dasyure_UI_Panels.Layout
            (Dasyure_UI_Panels.Remote_Instances).Slug.all & """>"
        & "<input type=""hidden"" name=""action"" value=""authorized-fetch"">"
        & "<div class=""inline field""><div class=""ui checkbox"">"
        & "<input type=""checkbox"" name=""on"" value=""1"" id=""xeno-af"""
        & (if On then " checked" else "") & ">"
        & "<label for=""xeno-af"">Only a signed request reads this "
        & "instance's ActivityPub documents</label></div></div>"
        & "<p class=""hint"">A server whose instance, or whose account, is "
        & "blocked here is refused even when it signs. An unsigned request "
        & "for an account gets its key only; web pages stay public.</p>"
        & "<button class=""ui primary button"" type=""submit"">Save</button>"
        & "</form>";
   end Authorized_Fetch_Card;

   function Policy_Page
     (User     : Dasyure_Storage.User;
      Config   : Dasyure_Server_Config.Server_Config;
      Instance : Boolean;
      Prefill  : String := "";
      Notice   : String := "") return Dasyure_HTTP_Response.Data
   is
      package Rows renames Dasyure_Remote_Policy_Rows;
      UID   : constant String := HTML_String (To_String (User.UID));
      Host  : constant String := HTML_String (To_String (Config.Host));
      Is_Admin : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
      Which : constant Dasyure_UI_Panels.Panel :=
        (if Instance then Dasyure_UI_Panels.Remote_Instances
         else Dasyure_UI_Panels.Remote_Users);
      Action : constant String :=
        HTML_String (To_String (User.Actor)) & "/admin/settings/"
        & Dasyure_UI_Panels.Layout (Which).Slug.all;
      Base : constant String :=
        (if Instance then To_String (Config.Basedir)
         else To_String (User.Basedir));
      Lines : Unbounded_String;
      Count : Natural := 0;

      --  Whether the flag is told to whoever it falls on, chosen each
      --  time a flag is set; ticked unless taken off.
      function Notify_Box (Form : String) return String is
        ("<label class=""xeno-policy-notify""><input type=""checkbox"""
         & " name=""notify"" value=""1"" checked" & Form & "> "
         & (if Instance then "Report to their admin" else "Tell them")
         & "</label>");

      --  Purge deletes what the target left here and keeps it out.
      function Purge_Box (Form : String; Checked : Boolean) return String is
        ("<label class=""xeno-policy-purge""><input type=""checkbox"""
         & " name=""purge"" value=""1"""
         & (if Checked then " checked" else "")
         & Form & "> Purge</label>");

      --  An account as name@server: from its address when that says it
      --  (/users/name), else from its profile kept here, else the address.
      --  A profile's name is shown only when it is a plain name.
      function Account_Name (Target : String) return String is
         use Ada.Strings.Fixed;
         Scheme : constant Natural := Index (Target, "://");
         Slash  : constant Natural :=
           (if Scheme = 0 then 0 else Index (Target, "/", Scheme + 3));
         Users  : constant String := "/users/";

         function Plain (Name : String) return Boolean is
           (Name /= "" and then
            (for all C of Name => C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
                                     | '_' | '-' | '.'));
      begin
         if Slash = 0 then
            return Target;
         end if;
         declare
            Server : constant String := Target (Scheme + 3 .. Slash - 1);
            Path   : constant String := Target (Slash .. Target'Last);
            Actor  : Dasyure_JSON.Value;
         begin
            if Dasyure_String_Helpers.Starts_With (Path, Users)
              and then Plain (Path (Path'First + Users'Length .. Path'Last))
            then
               return Path (Path'First + Users'Length .. Path'Last)
                 & "@" & Server;
            elsif Dasyure_Storage.Get_Object (Config, Target, Actor)
              and then Plain (String_Field (Actor, "preferredUsername"))
            then
               return String_Field (Actor, "preferredUsername") & "@" & Server;
            end if;
            return Target;
         end;
      end Account_Name;

      procedure Visit (Item : Rows.Row) is
         Target : constant String := HTML_String (To_String (Item.Target));
         Id     : constant String := "xeno-policy-row-" & Policy_Number (Count);
         Form   : constant String := " form=""" & Id & """";
      begin
         Count := Count + 1;
         Append
           (Lines,
            "<tr class=""xeno-policy-row"" data-target=""" & Target & """>"
            & "<td>"
            --  A link, in a new tab, to look at the account or the
            --  instance again without leaving the page: an account is its
            --  address, an instance its host.  Only web addresses.
            & (if Instance
               then "<a href=""https://" & Target & "/"" target=""_blank"""
                 & " rel=""noopener noreferrer"">" & Target & "</a>"
               elsif Dasyure_String_Helpers.Starts_With
                       (To_String (Item.Target), "https://")
                 or else Dasyure_String_Helpers.Starts_With
                       (To_String (Item.Target), "http://")
               then "<a href=""" & Target & """ target=""_blank"""
                 & " rel=""noopener noreferrer"" title=""" & Target & """>"
                 & HTML_String (Account_Name (To_String (Item.Target)))
                 & "</a>"
               else Target)
            & (if Item.Resurrected
               then " <span class=""ui tiny basic label"">resurrected</span>"
               else "")
            --  The rows the code wrote and keeps until somebody removes
            --  them say so.
            & (if To_String (Item.Origin) = Rows.Origin_Missing_Host
               then " <span class=""ui tiny basic label"">missing host</span>"
               elsif To_String (Item.Origin) = Rows.Origin_Protocol_Check
               then " <span class=""ui tiny basic label"">protocol check</span>"
               else "")
            & (if not Item.Purge then ""
               elsif Item.Purged = 0
               then " <span class=""ui tiny orange basic label"">"
                 & "purge pending</span>"
               else " <span class=""ui tiny red basic label"">purged "
                 & Policy_Purged_Date (Item.Purged) & "</span>")
            --  settings.js shows what applies: Purge with None, the notice
            --  when the flag is another, Save when something changed.
            & "</td><td class=""collapsing"">"
            & Policy_Level_Menu (Item.Level, Form)
            & "</td><td><div class=""xeno-policy-set"">"
            & Purge_Box (Form, Item.Purge) & Notify_Box (Form)
            & "</div></td><td class=""collapsing"">"
            & "<div class=""xeno-policy-buttons"">"
            & "<form id=""" & Id & """ method=""post"" action=""" & Action
            & """ class=""xeno-policy-change"">"
            & "<input type=""hidden"" name=""action"" value=""change"">"
            & "<input type=""hidden"" name=""target"" value=""" & Target
            & """><button class=""ui tiny primary button"" type=""submit"">"
            & "Save</button></form>"
            & "<form method=""post"" action=""" & Action
            & """ class=""xeno-policy-remove"">"
            & "<input type=""hidden"" name=""action"" value=""remove"">"
            & "<input type=""hidden"" name=""target"" value=""" & Target
            & """><button class=""ui tiny red basic button"" type=""submit"">"
            & "Remove</button></form>"
            & "</div></td></tr>");
      end Visit;

      Scan_OK : Boolean;
   begin
      if Instance and then not Is_Admin then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF,
            "text/plain");
      end if;

      Scan_OK := Rows.Scan (Base, Policy_Table (Base, Instance), Visit'Access);

      --  Built on the heap, a piece at a time (Dasyure_Page): the
      --  table of a few hundred flags is over a megabyte.
      declare
         Title : constant String :=
           (if Instance then "Flag remote instances" else "Flag remote users");
         procedure Content (Page : in out Dasyure_Page.Page) is
         begin
            Dasyure_Page.Add
              (Page, "<section class=""ui basic segment xeno-settings"">"
               & "<div class=""xeno-settings-head""><h2 class=""ui header"">"
               & "<i class=""" & Dasyure_UI_Panels.Layout (Which).Icon.all
               & " icon""></i><span class=""content"">" & Title
               & "<div class=""sub header"">"
               & (if Instance then Host else "@" & UID & "@" & Host)
               & "</div></span></h2></div>"
               & (if Notice = "" then ""
                  else "<div class=""ui message xeno-policy-notice"">"
                    & HTML_String (Notice) & "</div>"));
            Dasyure_Page.Add
              (Page, "<div class=""xeno-settings-panel"">"
               & "<h3 class=""ui dividing header"">"
               & "<i class=""plus icon""></i>"
               & "<span class=""content"">Add a flag</span></h3>"
               & "<form method=""post"" class=""ui form xeno-policy-add"""
               & " action=""" & Action & """>"
               & "<input type=""hidden"" name=""action"" value=""add"">"
               & "<div class=""fields"">"
               & "<div class=""field""><label>"
               & (if Instance then "Instance" else "Account") & "</label>"
               & "<input type=""text"" name=""target"" required"
               & " autocomplete=""off"" size=""28"" placeholder="""
               & (if Instance then "instance.example"
                  else "@name@instance.example") & """ value="""
               & HTML_String (Prefill) & """></div>"
               & "<div class=""field""><label>Flag</label>"
               & Policy_Level_Menu (Dasyure_Policy_Levels.Direct, "")
               & "</div>"
               & "<div class=""field""><label>&nbsp;</label>"
               & Notify_Box ("") & "</div>"
               & "<div class=""field""><label>&nbsp;</label>"
               & Purge_Box ("", False) & "</div>"
               & "<div class=""field""><label>&nbsp;</label>"
               & "<button class=""ui primary button"" type=""submit"">"
               & "Add</button></div></div>"
               & "</form></div>");
            Dasyure_Page.Add
              (Page, "<div class=""xeno-settings-panel"">"
               & "<h3 class=""ui dividing header"">"
               & "<i class=""table icon""></i>"
               & "<span class=""content"">Flags</span></h3>"
               & (if not Scan_OK
                  then "<div class=""ui small warning message"">The table "
                    & "could not be read completely.</div>"
                  else ""));
            if Count = 0 then
               Dasyure_Page.Add
                 (Page, "<div class=""ui small message"">No rows.</div>");
            else
               Dasyure_Page.Add
                 (Page, "<table class=""ui compact celled table "
                  & "xeno-policy-table""><thead><tr><th>"
                  & (if Instance then "Instance" else "Account") & "</th>"
                  & "<th>Flag</th><th>Options</th><th></th></tr></thead><tbody>");
               Dasyure_Page.Add (Page, Lines);
               Dasyure_Page.Add (Page, "</tbody></table>");
            end if;
            Dasyure_Page.Add (Page, "</div>");
            if Instance then
               Dasyure_Page.Add
                 (Page, "<div class=""xeno-settings-panel"">"
                  & Authorized_Fetch_Card (User, Config) & "</div>");
            end if;
            Dasyure_Page.Add (Page, "</section>");
         end Content;
         function Frame is new Settings_Frame (Content => Content);
      begin
         return Frame
           (User, Config, Which,
            Title, "");
      end;
   end Policy_Page;

   function Save_Policy
     (Request  : Dasyure_HTTP_Request.Data;
      User     : Dasyure_Storage.User;
      Config   : Dasyure_Server_Config.Server_Config;
      Instance : Boolean) return Dasyure_HTTP_Response.Data
   is
      package Rows renames Dasyure_Remote_Policy_Rows;
      P : constant Dasyure_HTTP_Parameters.List :=
        Dasyure_HTTP_Request.Parameters (Request);
      Is_Admin : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
      Action : constant String := Dasyure_HTTP_Parameters.Get (P, "action");
      Typed  : constant String :=
        Ada.Strings.Fixed.Trim
          (Dasyure_HTTP_Parameters.Get (P, "target"), Ada.Strings.Both);
      Flag_Text : constant String :=
        Ada.Strings.Fixed.Trim
          (Dasyure_HTTP_Parameters.Get (P, "flag"), Ada.Strings.Both);
      Base : constant String :=
        (if Instance then To_String (Config.Basedir)
         else To_String (User.Basedir));
      Table : constant String := Policy_Table (Base, Instance);
      Local_Host : constant String :=
        Dasyure_Storage.Instance_Hostname (To_String (Config.Baseurl));

      function Back (Notice : String) return Dasyure_HTTP_Response.Data is
        (Policy_Page (User, Config, Instance, Notice => Notice));

      procedure Log (Event, Target : String) is
      begin
         Dasyure_Log.Info_XULF
           (Context => "ui.remote-policy",
            Event   => Event,
            Reason  => "changed-by-hand",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("table", (if Instance then "instance" else "user"))
              & Dasyure_Log.Field ("target", Target)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,table,target,retry");
      end Log;

      procedure Log_Failure (Event, Target : String) is
      begin
         Dasyure_Log.Error_XULF
           (Context => "ui.remote-policy",
            Event   => Event,
            Reason  => "row-file-not-written",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 2,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("path", Table)
              & Dasyure_Log.Field ("target", Target)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,path,target,retry");
      end Log_Failure;

      --  The row's key: the actor's address, or the normalized host.
      --  Why says what was wrong when it comes back empty.
      procedure Resolve
        (Target : out Unbounded_String;
         Why    : out Unbounded_String) is
      begin
         Target := Null_Unbounded_String;
         Why := Null_Unbounded_String;
         if Typed = "" or else Typed'Length > 2048 then
            Why := To_Unbounded_String
              (if Instance then "Type the instance host."
               else "Type the account: @name@host or its address.");
            return;
         end if;
         if Instance then
            declare
               Host : constant String :=
                 Dasyure_Storage.Instance_Hostname (Typed);
            begin
               if Host = ""
                 or else not Dasyure_Instance_Policy_Helpers
                               .Valid_Probe_Host (Host)
               then
                  Why := To_Unbounded_String
                    (Typed & " is not an instance host.");
               elsif Host = Local_Host then
                  Why := To_Unbounded_String
                    ("That is this instance; the rules are for remote ones.");
               else
                  Target := To_Unbounded_String (Host);
               end if;
            end;
            return;
         end if;
         if Dasyure_String_Helpers.Starts_With (Typed, "https://")
           or else Dasyure_String_Helpers.Starts_With (Typed, "http://")
         then
            Target := To_Unbounded_String (Typed);
         elsif Dasyure_Account_Import_Helpers.Valid_Handle (Typed) then
            declare
               Found  : Dasyure_Storage.Text;
               WF_UID : Dasyure_Storage.Text;
               Status : constant Integer :=
                 Dasyure_S2S_HTTP.Webfinger_Request_Signed
                   (Config, User,
                    Dasyure_Account_Import_Helpers.Handle (Typed),
                    Found, WF_UID);
            begin
               if Status in 200 .. 299 and then To_String (Found) /= "" then
                  Target := To_Unbounded_String (To_String (Found));
               else
                  Why := To_Unbounded_String
                    ("Could not find " & Typed & ": its instance did not "
                     & "say who it is.");
                  return;
               end if;
            end;
         else
            Why := To_Unbounded_String
              (Typed & " is not an account: type @name@host or its "
               & "address.");
            return;
         end if;
         if Dasyure_Storage.Instance_Hostname (To_String (Target))
           = Local_Host
         then
            Target := Null_Unbounded_String;
            Why := To_Unbounded_String
              ("That account is on this instance; the rules are for "
               & "remote accounts.");
         end if;
      end Resolve;
   begin
      if Instance and then not Is_Admin then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF,
            "text/plain");
      end if;

      if Instance and then Action = "authorized-fetch" then
         declare
            On : constant Boolean :=
              Dasyure_HTTP_Parameters.Get (P, "on") = "1";
         begin
            if Dasyure_Server_Config.Save_Authorized_Fetch (Config, On) then
               Dasyure_Log.Info_XULF
                 (Context => "ui.remote-policy",
                  Event   => "authorized-fetch-changed",
                  Reason  => "changed-by-hand",
                  File    => "src/ui/dasyure_ui.adb",
                  Line    => 1,
                  Extra   =>
                    Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("on", Boolean'Image (On))
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "uid,on,retry");
               return Back (if On then "Authorized fetch is on."
                            else "Authorized fetch is off.");
            end if;
            Log_Failure ("authorized-fetch-not-saved", "authorized-fetch");
            return Back ("Could not save authorized fetch.");
         end;
      end if;

      if Action = "remove" then
         declare
            Old : Rows.Row;
         begin
            if Typed = "" or else not Rows.Find (Base, Table, Typed, Old) then
               return Back ("There is no row for " & Typed & ".");
            end if;
            --  Taken away by hand: a Follow still waiting for an answer
            --  does not write the row again.
            if not Instance
              and then not Dasyure_Storage.Excuse_Unanswered_Follow
                (User, Typed)
            then
               Log_Failure ("unanswered-follow-not-excused", Typed);
            end if;
            if not Rows.Remove (Base, Table, Typed) then
               Log_Failure ("row-not-removed", Typed);
               return Back
                 ("Could not remove the row for " & Typed
                  & "; the log says why.");
            end if;
            Log ("row-removed", Typed);
            return Back ("The row for " & Typed & " is gone.");
         end;
      elsif Action not in "add" | "change" then
         return Back ("Unknown action.");
      end if;

      declare
         Target : Unbounded_String;
         Why    : Unbounded_String;
         Old    : Rows.Row;
         Found  : Boolean;
         Item   : Rows.Row;
         Level  : Dasyure_Policy_Levels.Level;
         Known  : Boolean;
         Now : constant Natural := Rows.Now_Seconds;
      begin
         --  One of the five, by name; none chosen is Direct.
         if Flag_Text = "" then
            Level := Dasyure_Policy_Levels.Direct;
         else
            Dasyure_Policy_Levels.Parse (Flag_Text, Level, Known);
            if not Known then
               return Back ("Pick the flag from the menu.");
            end if;
         end if;
         if Action = "change" then
            Target := To_Unbounded_String (Typed);
            if Typed = "" or else not Rows.Find (Base, Table, Typed, Old) then
               return Back ("There is no row for " & Typed & ".");
            end if;
            Found := True;
         else
            Resolve (Target, Why);
            if Target = Null_Unbounded_String then
               return Back (To_String (Why));
            end if;
            Found := Rows.Find (Base, Table, To_String (Target), Old);
         end if;

         Item :=
           (Target      => Target,
            Level       => Level,
            --  The same flag saved again, a Purge ticked for instance,
            --  keeps where the row came from: a Missing Host row is
            --  known by its origin.  Another flag is the person's.
            Origin      =>
              (if Found and then Old.Level = Level then Old.Origin
               else To_Unbounded_String (Rows.Origin_Hand)),
            Resurrected => False,
            Created     => (if Found then Old.Created else Now),
            Changed     => Now,
            --  A purge done stays done while the box stays ticked; ticked
            --  again after it was cleared, it is done again.
            --  Purge goes with None only (Rows.To_Row).
            Purge       => Dasyure_HTTP_Parameters.Get (P, "purge") = "1"
                             and then Level = Dasyure_Policy_Levels.None,
            Purged      => 0);
         if Item.Purge and then Found and then Old.Purge then
            Item.Purged := Old.Purged;
         end if;

         if not Rows.Save (Base, Table, Item) then
            Log_Failure ("row-not-written", To_String (Target));
            return Back
              ("Could not save the row for " & To_String (Target)
               & "; the log says why.");
         end if;
         Log ((if Found then "row-changed" else "row-added"),
              To_String (Target));
         if Rows.Is_Block (Item, Instance) then
            Dasyure_Remote_Policy_Follows.Sever
              (Config, (if Instance then "" else To_String (User.UID)), Item);
         end if;
         --  Told to whoever it falls on, when asked: a new flag, or another
         --  flag than before; a flag the code set is never told.
         if Dasyure_HTTP_Parameters.Get (P, "notify") = "1"
           and then (not Found or else Old.Level /= Item.Level)
         then
            declare
               Rule : constant Dasyure_Remote_Policy.Limit :=
                 Rows.Effective (Item, Instance);
               Flag : constant String :=
                 Dasyure_Policy_Levels.Name (Item.Level);
            begin
               --  Sent from a task of its own: a remote slow to answer
               --  never holds the page.  The log says how it went.
               if not Instance then
                  Dasyure_Flag_Notice.Tell_Account_Later
                    (Config, User, To_String (Target), Flag, Rule);
                  return Back
                    ("Saved the row for " & To_String (Target)
                     & ". They are being told.");
               end if;
               Dasyure_Flag_Notice.Report_Instance_Later
                 (Config,
                  --  The address typed, port and all, when there is one.
                  Address =>
                    (if Action = "add"
                       and then Ada.Strings.Fixed.Index (Typed, "://") > 0
                     then Typed else To_String (Target)),
                  Host    => To_String (Target),
                  Flag    => Flag,
                  Rule    => Rule);
               return Back
                 ("Saved the row for " & To_String (Target)
                  & ". A report to their admin is on its way; an instance"
                  & " with neither an instance actor nor an admin becomes"
                  & " Not ActivityPub.");
            end;
         end if;
         return Back ("Saved the row for " & To_String (Target) & ".");
      end;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.remote-policy",
            Event   => "save-failed",
            Reason  => "exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 3,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,exception,retry");
         return Back ("That did not work; the log says why.");
   end Save_Policy;

   --  A rule as words: "10 days", "96 hours"; "10 / week", or 0; and how
   --  long a payload may wait in rate, or a dash where nothing waits.
   function Policy_Limit_Text
     (Values : Dasyure_Remote_Policy.Limit) return String
   is
      Day  : constant := Dasyure_Policy_Levels.Day;
      Hour : constant := Dasyure_Policy_Levels.Hour;

      function Span (Seconds : Natural) return String is
        (if Seconds = 0 then "none"
         elsif Seconds mod Day = 0
         then Policy_Number (Seconds / Day)
           & (if Seconds = Day then " day" else " days")
         else Policy_Number (Seconds / Hour)
           & (if Seconds = Hour then " hour" else " hours"));
   begin
      return
        "<td>" & Span (Values.Latency)
        & "</td><td>"
        & (if Values.Maximum = 0 then "0 / "
             & Dasyure_Remote_Policy_Rows.Period_Name (Values.Per)
           elsif Values.Maximum = Dasyure_Remote_Policy.Max_Count
           then "no limit"
           else Policy_Number (Values.Maximum) & " / "
             & Dasyure_Remote_Policy_Rows.Period_Name (Values.Per))
        & "</td><td>"
        & (if Values.Maximum = 0
             or else Values.Maximum = Dasyure_Remote_Policy.Max_Count
           then "&mdash;" else Span (Values.Expiry))
        & "</td>";
   end Policy_Limit_Text;

   function Flags_Page
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      UID   : constant String := HTML_String (To_String (User.UID));
      Host  : constant String := HTML_String (To_String (Config.Host));
      Which : constant Dasyure_UI_Panels.Panel :=
        Dasyure_UI_Panels.Flags;
      Lines : Unbounded_String;
   begin
      if not Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account))
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF,
            "text/plain");
      end if;
      for L in Dasyure_Policy_Levels.Level loop
         Append
           (Lines,
            "<tr class=""xeno-flag"" data-flag="""
            & Dasyure_Policy_Levels.Name (L) & """><td>"
            & Dasyure_Policy_Levels.Name (L) & "</td>"
            & Policy_Limit_Text (Dasyure_Policy_Levels.Weights (L))
            & "</tr>");
      end loop;
      declare
         procedure Content (Page : in out Dasyure_Page.Page) is
         begin
            Dasyure_Page.Add
              (Page, "<section class=""ui basic segment xeno-settings"">"
               & "<div class=""xeno-settings-head""><h2 class=""ui header"">"
               & "<i class=""" & Dasyure_UI_Panels.Layout (Which).Icon.all
               & " icon""></i><span class=""content"">Flags"
               & "<div class=""sub header"">" & Host
               & "</div></span></h2></div>"
               & "<div class=""xeno-settings-panel"">"
               & "<p>A row on an account or an instance carries one of these"
               & " five; the numbers are the same for everybody.</p>"
               & "<table class=""ui compact celled table xeno-flags"">"
               & "<thead><tr><th>Flag</th><th>Latency</th><th>Maximum</th>"
               & "<th>Expires after</th></tr></thead><tbody>");
            Dasyure_Page.Add (Page, Lines);
            Dasyure_Page.Add
              (Page, "</tbody></table></div>"
               & "</section>");
         end Content;
         function Frame is new Settings_Frame (Content => Content);
      begin
         return Frame
           (User, Config, Which,
            "Flags", "");
      end;
   end Flags_Page;


   function Account_Lists_Page
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      use Dasyure_Account_Lists;
      UID   : constant String := HTML_String (To_String (User.UID));
      Host  : constant String := HTML_String (To_String (Config.Host));
      Base  : constant String :=
        HTML_String (To_String (User.Actor))
        & "/admin/settings/"
        & Dasyure_UI_Panels.Layout (Dasyure_UI_Panels.Account_Lists)
            .Slug.all;
      Cards : Unbounded_String;

      function Title (Kind : List_Kind) return String is
        (case Kind is
           when Followers => "Followers",
           when Following => "Following",
           when Muted     => "Muted accounts",
           when Blocked   => "Blocked accounts",
           when Policy    => "Remote policy table");

      function Icon (Kind : List_Kind) return String is
        (case Kind is
           when Followers => "user friends",
           when Following => "users",
           when Muted     => "volume off",
           when Blocked   => "user slash",
           when Policy    => "table");

      function Hint (Kind : List_Kind) return String is
        (case Kind is
           when Followers =>
             "Who follows you.  It can be taken away but not brought "
             & "back: following is theirs to ask, nobody can be made to.",
           when Following =>
             "Whom you follow.  Bringing it back sends each of them a "
             & "follow request.",
           when Muted =>
             "Accounts you muted from a client app.  Bringing it back "
             & "blocks each of them and ends any follow between you.",
           when Blocked =>
             "Accounts you blocked.  Bringing it back blocks each of "
             & "them and ends any follow between you.",
           when Policy =>
             "Your whole table of rules on remote accounts, as it is.");

      --  What became of the latest import of this list.
      function Last_Import (Kind : List_Kind) return String is
         use Dasyure_JSON;
         S : constant Import_Summary := Summary (User, Kind);
         Running : constant Natural :=
           (if S.Accounts > S.Imported + S.Failed + S.Not_Queued
            then S.Accounts - S.Imported - S.Failed - S.Not_Queued else 0);
         Lines : Unbounded_String;

         function Image (N : Natural) return String is
           (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));
      begin
         if not S.Exists then
            return "";
         end if;
         for Index in 1 .. Length (S.Failures) loop
            Append
              (Lines,
               "<li>" & HTML_String (String_Field (Get (S.Failures, Index),
                                                   "account"))
               & ": " & HTML_String (String_Field (Get (S.Failures, Index),
                                                   "reason"))
               & "</li>");
         end loop;
         for Index in 1 .. Length (S.Invalid) loop
            Append
              (Lines,
               "<li>line "
               & Image (Natural_Field (Get (S.Invalid, Index), "line"))
               & ", not an account: "
               & HTML_String (String_Field (Get (S.Invalid, Index), "text"))
               & "</li>");
         end loop;
         return
           "<div class=""ui small message xeno-import-summary"">"
           & "<p>Last import, " & HTML_String (To_String (S.Created))
           & ": " & Image (S.Accounts) & " accounts &mdash; "
           & Image (S.Imported) & " done, "
           & Image (S.Failed) & " failed, "
           & Image (Running) & " still running"
           & (if S.Not_Queued > 0
              then ", " & Image (S.Not_Queued) & " not queued"
              else "")
           & (if S.Invalid_Count > 0
              then "; " & Image (S.Invalid_Count)
                   & " lines were not accounts"
              else "")
           & ".</p>"
           & (if Length (Lines) > 0
              then "<ul class=""list"">" & To_String (Lines) & "</ul>"
              else "")
           & "</div>";
      end Last_Import;

      function Import_Form (Kind : List_Kind) return String is
        ("<form class=""ui form xeno-import-form"" method=""post"""
         & " enctype=""multipart/form-data"" action=""" & Base & "/"
         & Name (Kind) & """>"
         & "<input type=""file"" name=""list_csv"" required"
         & " accept="".csv,text/csv,text/plain"">"
         & "<button type=""submit"" class=""ui basic button"">"
         & "<i class=""upload icon""></i>Import</button></form>"
         & Last_Import (Kind));
   begin
      for Kind in List_Kind loop
         Append
           (Cards,
            "<section class=""xeno-csv-card xeno-account-list-card"">"
            & "<div class=""header""><i class=""" & Icon (Kind)
            & " icon""></i> " & Title (Kind) & "</div>"
            & "<p class=""hint"">" & Hint (Kind) & "</p>"
            & "<a class=""ui basic button"" download href=""" & Base & "/"
            & Name (Kind) & ".csv""><i class=""download icon""></i>"
            & "Export</a>"
            & (if Importable (Kind) then Import_Form (Kind) else "")
            & "</section>");
      end loop;

      declare
         procedure Content (Page : in out Dasyure_Page.Page) is
         begin
            Dasyure_Page.Add
              (Page, "<section class=""ui basic segment xeno-settings"">"
               & "<div class=""xeno-settings-head""><h2 class=""ui header"">"
               & "<i class=""exchange icon""></i>"
               & "<span class=""content"">Import / export"
               & "<div class=""sub header"">"
               & "@" & UID & "@" & Host & "</div></span></h2></div>"
               & "<div class=""xeno-settings-panel xeno-csv-stack"">");
            Dasyure_Page.Add (Page, Cards);
            Dasyure_Page.Add
              (Page, "</div>"
               & "</section>");
         end Content;
         function Frame is new Settings_Frame (Content => Content);
      begin
         return Frame
           (User, Config, Dasyure_UI_Panels.Account_Lists,
            "Import / export", "");
      end;
   end Account_Lists_Page;

   function Groups_Page
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      Notice : String := "")
      return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      UID   : constant String := HTML_String (To_String (User.UID));
      Host  : constant String := HTML_String (To_String (Config.Host));
      Page_URL : constant String :=
        HTML_String (To_String (User.Actor)) & "/admin/settings/"
        & Dasyure_UI_Panels.Layout (Dasyure_UI_Panels.Groups).Slug.all;
      Action : constant String := Page_URL & "/unfollow";
      Groups : constant Dasyure_JSON.Value :=
        Dasyure_Groups.Federation.Followed_Groups
          (Dasyure_Group_Port.For_Reader (Config, User));
      Rows  : Unbounded_String;
      Count : Natural := 0;
   begin
      for Index in 1 .. Length (Groups) loop
         declare
            Group : constant Dasyure_JSON.Value := Get (Groups, Index);
            ID : constant String := String_Field (Group, "id");
            Preferred : constant String :=
              String_Field (Group, "preferredUsername");
            Name : constant String :=
              String_Field
                (Group, "name", (if Preferred /= "" then Preferred else ID));
            Group_Host : constant String :=
              (if Is_HTTP_URL (ID)
                 and then ID'First = 1
                 and then ID'Length <= Dasyure_URL_Helpers.Max_URL_Length
               then Dasyure_URL_Helpers.Host_Part (ID)
               else "");
            Address : constant String :=
              (if Preferred /= "" and then Group_Host /= ""
               then "!" & Preferred & "@" & Group_Host else ID);
            --  Lemmy and NodeBB both say it on the community itself.
            Mods_Only : constant Boolean :=
              Boolean_Field (Group, "postingRestrictedToMods");
         begin
            if ID /= "" and then Is_HTTP_URL (ID) then
               Count := Count + 1;
               Append
                 (Rows,
                  "<div class=""item xeno-group-row"">"
                  & "<div class=""right floated content"">"
                  & "<form method=""post"" action=""" & Action & """>"
                  & "<input type=""hidden"" name=""actor"" value="""
                  & HTML_String (ID) & """>"
                  & "<button type=""submit"" class=""ui small basic red button"">"
                  & "<i class=""sign out alternate icon""></i>Unsubscribe"
                  & "</button></form></div>"
                  & "<i class=""comments outline icon""></i>"
                  & "<div class=""content"">"
                  & "<a class=""header"" href=""" & HTML_String (ID) & """>"
                  & HTML_String (Name) & "</a>"
                  & "<div class=""description"">" & HTML_String (Address)
                  & "</div>"
                  & "<div class=""xeno-group-status"">"
                  & "<span class=""ui tiny green label"">Following</span> "
                  & "<span class=""ui tiny green label"">Can reply</span> "
                  & (if Mods_Only
                     then "<span class=""ui tiny orange label"">"
                          & "New posts: moderators only</span>"
                     else "<span class=""ui tiny green label"">"
                          & "Can post</span>")
                  & "</div></div></div>");
            end if;
         end;
      end loop;

      declare
         procedure Content (Page : in out Dasyure_Page.Page) is
         begin
            Dasyure_Page.Add
              (Page, "<section class=""ui basic segment xeno-settings"">"
               & "<div class=""xeno-settings-head""><h2 class=""ui header"">"
               & "<i class=""comments outline icon""></i>"
               & "<span class=""content"">Groups"
               & "<div class=""sub header"">"
               & "@" & UID & "@" & Host & "</div></span></h2></div>"
               & "<div class=""xeno-settings-panel"">"
               & "<p class=""hint"">Lemmy communities, NodeBB categories and "
               & "other ActivityPub groups you follow.  Replies to a group's "
               & "posts reach the group whether or not you follow it.</p>");
            if Notice /= "" then
               Dasyure_Page.Add
                 (Page,
                  "<div class=""ui info message"">" & HTML_String (Notice)
                  & "</div>");
            end if;
            Dasyure_Page.Add
              (Page,
               "<form class=""ui form"" method=""post"" action="""
               & Page_URL & "/follow"">"
               & "<div class=""ui action input fluid"">"
               & "<input type=""text"" name=""group"" required"
               & " placeholder=""!community@instance"">"
               & "<button type=""submit"" class=""ui primary button"">"
               & "<i class=""plus icon""></i>Follow</button></div></form>");
            if Count = 0 then
               Dasyure_Page.Add
                 (Page, "<div class=""ui message"">You follow no groups.</div>");
            else
               Dasyure_Page.Add
                 (Page, "<div class=""ui relaxed divided list"">");
               Dasyure_Page.Add (Page, Rows);
               Dasyure_Page.Add (Page, "</div>");
            end if;
            Dasyure_Page.Add
              (Page, "</div></section>");
         end Content;
         function Frame is new Settings_Frame (Content => Content);
      begin
         return Frame
           (User, Config, Dasyure_UI_Panels.Groups,
            "Groups", "");
      end;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.groups",
            Event   => "page-failed",
            Reason  => "groups-page-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,exception,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "cannot show the groups" & ASCII.LF,
            "text/plain");
   end Groups_Page;

   function Follow_Group
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      P : constant Dasyure_HTTP_Parameters.List :=
        Dasyure_HTTP_Request.Parameters (Request);
      Given : constant String :=
        Ada.Strings.Fixed.Trim
          (Dasyure_HTTP_Parameters.Get (P, "group"), Ada.Strings.Both);
      --  Lemmy writes a community !name@host; WebFinger wants name@host.
      Query : constant String :=
        (if Given'Length > 1 and then Given (Given'First) = '!'
         then "@" & Given (Given'First + 1 .. Given'Last)
         elsif Given'Length > 1 and then Given (Given'First) /= '@'
           and then not Is_HTTP_URL (Given)
         then "@" & Given
         else Given);
      Actor : Unbounded_String;
   begin
      if Given = "" then
         return Groups_Page (User, Config, "Write the group to follow.");
      end if;
      if Is_HTTP_URL (Query) then
         Actor := To_Unbounded_String (Query);
      else
         declare
            Found : Dasyure_Storage.Text;
            UID   : Dasyure_Storage.Text;
            Code  : constant Integer :=
              Dasyure_S2S_HTTP.Webfinger_Request_Signed
                (Config, User, Query, Found, UID);
         begin
            if Code not in 200 .. 299 or else Length (Found) = 0 then
               return Groups_Page
                 (User, Config, Given & " was not found.");
            end if;
            Actor := Found;
         end;
      end if;
      declare
         Object : Dasyure_JSON.Value;
         Code : constant Integer :=
           Dasyure_S2S_HTTP.Actor_Request
             (Config, User, To_String (Actor), Object);
      begin
         if Code not in 200 .. 299 then
            return Groups_Page
              (User, Config, Given & " did not answer; try again later.");
         elsif String_Field (Object, "type") /= "Group" then
            return Groups_Page
              (User, Config, Given & " is not a group.");
         elsif not Dasyure_Queue.Follow_Actor
           (Config, User, To_String (Actor))
         then
            Dasyure_Log.Error_XULF
              (Context => "ui.groups",
               Event   => "follow-failed",
               Reason  => "group-follow-not-queued",
               File    => "src/ui/dasyure_ui.adb",
               Line    => 1,
               Extra   =>
                 Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("actor", To_String (Actor))
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields => "uid,actor,retry");
            return Groups_Page
              (User, Config, "The follow to " & Given & " could not be sent.");
         end if;
         return Groups_Page
           (User, Config,
            "Follow sent to " & Given & ".  The group appears here once it "
            & "accepts.");
      end;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.groups",
            Event   => "follow-failed",
            Reason  => "group-follow-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,exception,retry");
         return Groups_Page (User, Config, "That did not work.");
   end Follow_Group;

   function Unfollow_Group
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      P : constant Dasyure_HTTP_Parameters.List :=
        Dasyure_HTTP_Request.Parameters (Request);
      Actor : constant String := Dasyure_HTTP_Parameters.Get (P, "actor");
      Target : constant String :=
        To_String (User.Actor) & "/admin/settings/"
        & Dasyure_UI_Panels.Layout (Dasyure_UI_Panels.Groups).Slug.all;
      Result : Dasyure_HTTP_Response.Data :=
        Dasyure_HTTP_Response.Acknowledge
          (Dasyure_HTTP_Messages.S303, Target, "text/html; charset=utf-8");
   begin
      --  Only a group this account follows: the button is not a general
      --  unfollow door.
      if Actor /= ""
        and then Dasyure_Storage.Is_Following (User, Actor)
      then
         declare
            Cached : Dasyure_JSON.Value;
         begin
            if Dasyure_Storage.Get_Following_Actor (User, Actor, Cached)
              and then String_Field (Cached, "type") = "Group"
              and then not Dasyure_Queue.Unfollow_Actor (Config, User, Actor)
            then
               Dasyure_Log.Error_XULF
                 (Context => "ui.groups",
                  Event   => "unfollow-failed",
                  Reason  => "group-unfollow-not-queued",
                  File    => "src/ui/dasyure_ui.adb",
                  Line    => 1,
                  Extra   =>
                    Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("actor", Actor)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,retry");
            end if;
         end;
      end if;
      Dasyure_HTTP_Response.Set_Location (Result, Target);
      return Result;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.groups",
            Event   => "unfollow-failed",
            Reason  => "group-unfollow-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,exception,retry");
         Dasyure_HTTP_Response.Set_Location (Result, Target);
         return Result;
   end Unfollow_Group;

   function Export_Account_List
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config;
      File   : String) return Dasyure_HTTP_Response.Data
   is
      Found : Boolean := False;
      Kind  : Dasyure_Account_Lists.List_Kind;
   begin
      if File'Length > 4
        and then File (File'Last - 3 .. File'Last) = ".csv"
      then
         Dasyure_Account_Lists.Resolve
           (File (File'First .. File'Last - 4), Found, Kind);
      end if;
      if not Found then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF,
            "text/plain");
      end if;

      declare
         Result : Dasyure_HTTP_Response.Data :=
           Dasyure_HTTP_Response.Build
             ("text/csv; charset=utf-8",
              Dasyure_Account_Lists.Export (Config, User, Kind));
      begin
         Dasyure_HTTP_Response.Add_Header
           (Result, "Content-Disposition",
            "attachment; filename=""" & File & """");
         return Result;
      end;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.account-lists",
            Event   => "export-failed",
            Reason  => "account-list-export-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("list", File)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,list,exception,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "cannot export the list" & ASCII.LF,
            "text/plain");
   end Export_Account_List;

   function Import_Account_List
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config;
      List    : String) return Dasyure_HTTP_Response.Data
   is
      pragma Unreferenced (Config);
      Attachments : constant Dasyure_HTTP_Attachments.List :=
        Dasyure_HTTP_Request.Attachments (Request);
      Found  : Boolean;
      Kind   : Dasyure_Account_Lists.List_Kind;
      Path   : Unbounded_String;

      function Refused (Why : String) return Dasyure_HTTP_Response.Data is
        (Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, Why & ASCII.LF, "text/plain"));
   begin
      Dasyure_Account_Lists.Resolve (List, Found, Kind);
      if not Found or else not Dasyure_Account_Lists.Importable (Kind) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF,
            "text/plain");
      end if;

      for Index in 1 .. Dasyure_HTTP_Attachments.Count (Attachments) loop
         declare
            Item : constant Dasyure_HTTP_Attachments.Element :=
              Dasyure_HTTP_Attachments.Get (Attachments, Index);
         begin
            if Dasyure_HTTP_Attachments.Content_Id (Item) = "list_csv" then
               Path := To_Unbounded_String
                 (Dasyure_HTTP_Attachments.Local_Filename (Item));
            end if;
         end;
      end loop;

      case Dasyure_Account_Lists.Start_Import
        (User, Kind, To_String (Path))
      is
         when Dasyure_Account_Lists.Not_A_File =>
            return Refused ("no list was uploaded, or it holds no lines");
         when Dasyure_Account_Lists.Too_Large =>
            return Refused ("the list is larger than 1 MiB");
         when Dasyure_Account_Lists.Too_Many =>
            return Refused ("the list holds more than 5000 accounts");
         when Dasyure_Account_Lists.Not_Importable =>
            return Refused ("this list cannot be imported");
         when Dasyure_Account_Lists.Started
            | Dasyure_Account_Lists.Queue_Failed =>
            --  Both go back to the page: what was queued runs, and the
            --  lines that were not are counted there.
            declare
               Target : constant String :=
                 To_String (User.Actor) & "/admin/settings/"
                 & Dasyure_UI_Panels.Layout
                     (Dasyure_UI_Panels.Account_Lists).Slug.all;
               Result : Dasyure_HTTP_Response.Data :=
                 Dasyure_HTTP_Response.Acknowledge
                   (Dasyure_HTTP_Messages.S303, Target,
                    "text/html; charset=utf-8");
            begin
               Dasyure_HTTP_Response.Set_Location (Result, Target);
               return Result;
            end;
      end case;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.account-lists",
            Event   => "import-failed",
            Reason  => "account-list-import-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("list", List)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,list,exception,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "cannot import the list" & ASCII.LF,
            "text/plain");
   end Import_Account_List;

   function Settings_Page
     (User     : Dasyure_Storage.User;
      Config   : Dasyure_Server_Config.Server_Config;
      Which : Dasyure_UI_Panels.Form_Panel :=
        Dasyure_UI_Panels.Profile) return Dasyure_HTTP_Response.Data
   is
      JSON   : constant Dasyure_JSON.Value := User_Config (User);
      UID    : constant String := HTML_String (To_String (User.UID));
      Host   : constant String := HTML_String (To_String (Config.Host));
      Actor  : constant String := HTML_String (To_String (User.Actor));
      Action : constant String :=
        Actor & "/admin/settings/"
        & Dasyure_UI_Panels.Layout (Which).Slug.all;
      --  Where the identity tools answer: they are not panels.
      Resettle : constant String := Actor & "/admin/user-setup/advanced/resettle";

      --  FEP-7628, both ways: the account this one is also known as,
      --  which a move here needs; and the move away, final once made.
      function Moving_HTML return String is
         Linked : constant String :=
           HTML_String
             (if String_Field (JSON, "alias_raw") /= ""
              then String_Field (JSON, "alias_raw")
              else To_String (User.Alias));
         Since : constant Ada.Calendar.Time :=
           Ada.Calendar.Conversions.To_Ada_Time
             (Interfaces.C.long (User.Moved_At));
         Ends  : constant Ada.Calendar.Time :=
           Ada.Calendar."+"
             (Since, Duration (Dasyure_Queue.Moved_Account_Days * 86_400));
      begin
         return "<hr class=""xeno-resettling-divider"">"
           & "<div class=""header""><i class=""shipping fast icon""></i> "
           & "Moving</div>"
           & "<div class=""xeno-resettling-grid"">"
           & "<div class=""xeno-resettling-step"">"
           & "<h4 class=""ui header"">Also known as</h4>"
           & "<p>The account you come from. To move here, name it, then "
           & "start the move on the old server.</p>"
           & "<form method=""post"" action=""" & Resettle & "/aka"">"
           & "<div class=""field""><input type=""text"" name=""account"""
           & " value=""" & Linked & """ placeholder=""@name@example.org"""
           & " maxlength=""320""></div>"
           & "<button type=""submit"" class=""ui fluid labeled icon button"">"
           & "<i class=""linkify icon""></i>Save</button></form></div>"
           & "<div class=""xeno-resettling-step"">"
           & "<h4 class=""ui header"">Move to another account</h4>"
           & (if Length (User.Moved_To) > 0 then
                "<div class=""ui warning message xeno-moved"">"
                & "This account moved to <code>"
                & HTML_String (To_String (User.Moved_To)) & "</code> on "
                & Ada.Calendar.Formatting.Image (Since) (1 .. 10)
                & ". It is read-only, and is deleted on "
                & Ada.Calendar.Formatting.Image (Ends) (1 .. 10)
                & ", leaving a tombstone that points to the new account."
                & "</div>"
              elsif Dasyure_Instance_Health_Helpers.Is_Instance_Admin
                (To_String (User.UID), To_String (Config.Admin_Account))
              then
                "<p>The administrator's account cannot move.</p>"
              else
                "<p>Your followers are asked to follow the new account, "
                & "which must name this one as also known as. This account "
                & "then becomes read-only, and is deleted after "
                & Ada.Strings.Fixed.Trim
                    (Integer'Image (Dasyure_Queue.Moved_Account_Days),
                     Ada.Strings.Both)
                & " days, leaving a tombstone. This cannot be undone.</p>"
                & "<form method=""post"" action=""" & Resettle & "/move"">"
                & "<div class=""field""><input type=""text"" name=""account"""
                & " required placeholder=""@name@example.org"""
                & " maxlength=""320""></div>"
                & "<div class=""field""><div class=""ui checkbox"">"
                & "<input type=""checkbox"" name=""confirm"" value=""yes"""
                & " required id=""xeno-move-confirm"">"
                & "<label for=""xeno-move-confirm"">I understand that this "
                & "account becomes read-only and is then deleted.</label>"
                & "</div></div>"
                & "<button type=""submit"" class=""ui orange fluid labeled "
                & "icon button""><i class=""shipping fast icon""></i>"
                & "Move this account</button></form>")
           & "</div></div>";
      end Moving_HTML;

      Name      : constant String :=
        HTML_String (String_Field (JSON, "name", UID));
      Avatar    : constant String :=
        HTML_String (String_Field (JSON, "avatar"));
      Header    : constant String :=
        HTML_String (String_Field (JSON, "header"));
      Bio       : constant String := HTML_String (String_Field (JSON, "bio"));
      CW        : constant String := String_Field (JSON, "cw");
      Purge     : constant String :=
        HTML_String (Number_Field (JSON, "purge_days"));
      Latitude  : constant String :=
        HTML_String (String_Field (JSON, "latitude"));
      Longitude : constant String :=
        HTML_String (String_Field (JSON, "longitude"));
      Metadata  : constant String :=
        HTML_String (String_Field (JSON, "metadata"));
      Post_Lang : constant String :=
        HTML_String (String_Field (JSON, "post_langs"));
      Only_Lang : constant String :=
        HTML_String (String_Field (JSON, "only_langs"));
      Profile_Image_Max_MiB : constant String :=
        Dasyure_Number_Format_Helpers.Natural_Image
          (Dasyure_Form_Helpers.Max_Profile_Image_Bytes / (1_024 * 1_024));

      --  Instance rules, the administrator's only: who stays on it.
      function Account_Expiry_Fields return String is
         function Field
           (Name, Label, Hint : String;
            Which : Dasyure_Account_Expiry.Rule) return String
         is
           ("<div class=""field""><label>" & Label & "</label>"
            & "<input type=""number"" min=""0"" max="""
            & Dasyure_Account_Expiry.Max_Days'Image (2 .. 6)
            & """ name=""" & Name & """ value="""
            & Ada.Strings.Fixed.Trim
                (Natural'Image (Dasyure_Account_Expiry.Days (Config, Which)),
                 Ada.Strings.Both)
            & """><div class=""hint"">" & Hint
            & " Use 0 to never remove anybody for it.</div></div>");
      begin
         if not Dasyure_Instance_Health_Helpers.Is_Instance_Admin
           (To_String (User.UID), To_String (Config.Admin_Account))
         then
            return "";
         end if;
         return
           "<h4 class=""ui header"">Accounts on this instance</h4>"
           & Field
               ("expiry_inactive_days",
                "Remove accounts that have not posted for (days)",
                "Counted from the last post, a reply too, not a boost; for "
                & "accounts that have not posted since this was set, from "
                & "the day it was set. Yours is never removed.",
                Dasyure_Account_Expiry.Inactivity)
           & Field
               ("expiry_profile_days",
                "Remove accounts still without name, bio and avatar after "
                & "(days)",
                "Counted from the account's creation: one of the three "
                & "missing is enough. Yours is never removed.",
                Dasyure_Account_Expiry.Incomplete_Profile);
      end Account_Expiry_Fields;

      function Quote_Choice (Name, Label : String) return String is
        ("<option value=""" & Name & """"
         & (if Dasyure_Quote_Helpers.Name_Of
                 (Dasyure_Quote_Helpers.Policy_Of
                    (String_Field (JSON, "quote_policy"))) = Name
            then " selected" else "")
         & ">" & Label & "</option>");

      --  One subject per window.  The groups below are the panels the
      --  one big form used to stack together, moved rather than
      --  rewritten: every field keeps the markup it had.
      procedure Add_Panel (Page : in out Dasyure_Page.Page) is
      begin
         case Which is
            when Dasyure_UI_Panels.Profile =>
               Dasyure_Page.Add
                 (Page,
                  "<h3 class=""ui dividing header"">"
                  & "<i class=""id badge outline icon""></i>"
                  & "<span class=""content"">Profile</span></h3>"
                  & "<div class=""field""><label>Display name</label>"
                  & "<input type=""text"" name=""name"" value=""" & Name
                  & """ placeholder=""Your name""></div>"
                  & "<div class=""field""><label>Bio</label>"
                  & "<textarea name=""bio"" rows=""4"""
                  & " placeholder=""Write about yourself here..."">");
               Dasyure_Page.Add (Page, Bio);
               Dasyure_Page.Add
                 (Page,
                  "</textarea></div>"
                  & "<div class=""field""><label>Profile metadata</label>"
                  & "<textarea name=""metadata"" rows=""4"""
                  & " placeholder=""Blog=https://example.com/my-blog&#10;"
                  & "GPG Key=1FA54"">");
               Dasyure_Page.Add (Page, Metadata);
               Dasyure_Page.Add
                 (Page,
                  "</textarea>"
                  & "<div class=""hint"">One key=value pair per line."
                  & "</div></div>"
                  & "<h3 class=""ui dividing header"">"
                  & "<i class=""image outline icon""></i>"
                  & "<span class=""content"">Media</span></h3>"
                  & "<div class=""field""><label>Avatar URL</label>"
                  & "<input type=""url"" name=""avatar"" value=""" & Avatar
                  & """></div>"
                  & "<div class=""field""><label>Avatar image"
                  & " <small class=""xeno-upload-limit"">(maximum "
                  & Profile_Image_Max_MiB & " MiB)</small></label>"
                  & "<input type=""file"" name=""avatar_file""></div>"
                  & "<div class=""field""><div class=""ui checkbox"">"
                  & "<input type=""checkbox"" name=""avatar_delete"">"
                  & "<label>Delete current avatar</label>"
                  & "</div></div>"
                  & "<div class=""field""><label>Header image URL</label>"
                  & "<input type=""url"" name=""header"" value=""" & Header
                  & """></div>"
                  & "<div class=""field""><label>Header image"
                  & " <small class=""xeno-upload-limit"">(maximum "
                  & Profile_Image_Max_MiB & " MiB)</small></label>"
                  & "<input type=""file"" name=""header_file""></div>"
                  & "<div class=""field""><div class=""ui checkbox"">"
                  & "<input type=""checkbox"" name=""header_delete"">"
                  & "<label>Delete current header image</label>"
                  & "</div></div>"
                  & "<h3 class=""ui dividing header"">"
                  & "<i class=""eye icon""></i>"
                  & "<span class=""content"">Preview</span></h3>");
               if Header /= "" then
                  Dasyure_Page.Add
                    (Page,
                     "<img class=""xeno-settings-banner"" alt="""" src="""
                     & Header & """>");
               else
                  Dasyure_Page.Add
                    (Page,
                     "<div class=""ui placeholder segment"">"
                     & "<div class=""ui icon header"">"
                     & "<i class=""image outline icon""></i>No header"
                     & "</div></div>");
               end if;
               if Avatar /= "" then
                  Dasyure_Page.Add
                    (Page,
                     "<p><img class=""xeno-settings-avatar"" alt="""" src="""
                     & Avatar & """></p>");
               end if;
               Dasyure_Page.Add
                 (Page,
                  "<h4 class=""ui header"">" & Name
                  & "<div class=""sub header"">@" & UID & "@" & Host
                  & "</div></h4>");
            when Dasyure_UI_Panels.Publishing =>
               Dasyure_Page.Add
                 (Page,
                  "<h3 class=""ui dividing header"">"
                  & "<i class=""paper plane outline icon""></i>"
                  & "<span class=""content"">Publishing</span></h3>"
                  & "<div class=""field"">"
                  & "<div class=""ui toggle checkbox"">"
                  & "<input id=""cw"" type=""checkbox"" name=""cw"""
                  & Checked (CW = "open") & ">"
                  & "<label for=""cw"">Always show sensitive content"
                  & "</label></div></div>"
                  & "<div class=""field"">"
                  & "<label for=""quote_policy"">Who may quote my public "
                  & "posts</label>"
                  & "<select id=""quote_policy"" name=""quote_policy"">"
                  & Quote_Choice ("everyone", "Everyone")
                  & Quote_Choice ("followers", "My followers")
                  & Quote_Choice ("nobody", "Nobody")
                  & "</select>"
                  & "<div class=""hint"">For quotes made from now on. One "
                  & "already made is withdrawn from the quote itself."
                  & "</div></div>"
                  & "<div class=""grouped fields"">"
                  & "<div class=""field"">"
                  & "<div class=""ui toggle checkbox"">"
                  & "<input type=""checkbox"" name=""auto_boost"""
                  & Checked (Boolean_Field (JSON, "auto_boost")) & ">"
                  & "<label>Auto-boost all mentions to this account"
                  & "</label></div></div>"
                  & "<div class=""field"">"
                  & "<div class=""ui toggle checkbox"">"
                  & "<input type=""checkbox"" name=""repair_follows"""
                  & Checked (Boolean_Field (JSON, "repair_follows", True))
                  & ">"
                  & "<label>Follow again who writes to you as to a "
                  & "follower, and who stopped writing while still posting"
                  & "</label></div></div>");
            when Dasyure_UI_Panels.Account =>
               Dasyure_Page.Add
                 (Page,
                  "<h3 class=""ui dividing header"">"
                  & "<i class=""user secret icon""></i>"
                  & "<span class=""content"">This account</span></h3>"
                  & "<div class=""field"">"
                  & "<div class=""ui toggle checkbox"">"
                  & "<input type=""checkbox"" name=""bot"""
                  & Checked (Boolean_Field (JSON, "bot")) & ">"
                  & "<label>This account is a bot</label></div></div>"
                  & "<div class=""field"">"
                  & "<div class=""ui toggle checkbox"">"
                  & "<input type=""checkbox"" name=""private"""
                  & Checked (Boolean_Field (JSON, "private")) & ">"
                  & "<label>This account is private</label></div></div>"
                  & "<div class=""field"">"
                  & "<div class=""ui toggle checkbox"">"
                  & "<input type=""checkbox"" name=""indexable"""
                  & Checked (Boolean_Field (JSON, "indexable")) & ">"
                  & "<label>Let other servers' search find my public posts"
                  & "</label></div><div class=""hint"">Published as "
                  & "indexable: honoured by the servers that read it, not a "
                  & "guarantee.</div></div>");
            when Dasyure_UI_Panels.Followers_Policy =>
               Dasyure_Page.Add
                 (Page,
                  "<h3 class=""ui dividing header"">"
                  & "<i class=""user plus icon""></i>"
                  & "<span class=""content"">Who may follow</span></h3>"
                  & "<div class=""field"">"
                  & "<div class=""ui toggle checkbox"">"
                  & "<input type=""checkbox"" name=""drop_dm_from_unknown"""
                  & Checked (Boolean_Field (JSON, "drop_dm_from_unknown"))
                  & ">"
                  & "<label>Drop direct messages from people you don't "
                  & "follow</label></div></div>"
                  & "<div class=""field"">"
                  & "<div class=""ui toggle checkbox"">"
                  & "<input type=""checkbox"" name=""approve_followers"""
                  & Checked (Boolean_Field (JSON, "approve_followers")) & ">"
                  & "<label>Follow requests must be approved</label>"
                  & "</div></div>"
                  & "<div class=""field"">"
                  & "<div class=""ui toggle checkbox"">"
                  & "<input type=""checkbox"""
                  & " name=""disable_follow_maturity_gate"""
                  & Checked
                      (Boolean_Field (JSON, "disable_follow_maturity_gate"))
                  & ">"
                  & "<label>Allow follow requests from accounts with fewer "
                  & "than 3 original posts</label></div></div>");
            when Dasyure_UI_Panels.Location =>
               Dasyure_Page.Add
                 (Page,
                  "<h3 class=""ui dividing header"">"
                  & "<i class=""map marker alternate icon""></i>"
                  & "<span class=""content"">Location</span></h3>"
                  & "<div class=""two fields"">"
                  & "<div class=""field""><label>Latitude</label>"
                  & "<input type=""text"" name=""latitude"" value="""
                  & Latitude & """></div>"
                  & "<div class=""field""><label>Longitude</label>"
                  & "<input type=""text"" name=""longitude"" value="""
                  & Longitude & """></div></div>");
            when Dasyure_UI_Panels.Retention =>
               Dasyure_Page.Add
                 (Page,
                  "<h3 class=""ui dividing header"">"
                  & "<i class=""calendar alternate outline icon""></i>"
                  & "<span class=""content"">Retention</span></h3>"
                  & "<div class=""field"">"
                  & "<label>Maximum days to keep posts</label>"
                  & "<input type=""number"" name=""purge_days"" value="""
                  & Purge & """>"
                  & "<div class=""hint"">Counted from the post's date, or "
                  & "from when it reached this server if that came first. "
                  & "Use 0 to keep the server default.</div></div>");
               Dasyure_Page.Add (Page, Account_Expiry_Fields);
            when Dasyure_UI_Panels.Languages =>
               Dasyure_Page.Add
                 (Page,
                  "<h3 class=""ui dividing header"">"
                  & "<i class=""language icon""></i>"
                  & "<span class=""content"">Languages</span></h3>"
                  & "<div class=""field"">"
                  & "<label>Language of your posts</label>"
                  & "<input type=""text"" name=""post_langs"" value="""
                  & Post_Lang & """ placeholder=""it en de"">"
                  & "<div class=""hint"">A post you write without choosing "
                  & "a language is marked with the first one here.</div>"
                  & "</div>"
                  & "<div class=""field"">"
                  & "<label>Show only posts written in these languages"
                  & "</label>"
                  & "<input type=""text"" name=""only_langs"" value="""
                  & Only_Lang & """ placeholder=""it en de"">"
                  & "<div class=""hint"">Home and the federated timeline "
                  & "leave out posts in any other language. Empty shows "
                  & "every language. &quot;de&quot; takes de-AT and de-CH "
                  & "too. Posts that name no language, your own, direct "
                  & "ones and those that name you always stay.</div></div>");
            when Dasyure_UI_Panels.Alias =>
               Dasyure_Page.Add
                 (Page,
                  "<h3 class=""ui dividing header"">"
                  & "<i class=""at icon""></i>"
                  & "<span class=""content"">Alias</span></h3>"
                  & "<p class=""hint"">Let another account address resolve "
                  & "to this canonical profile. The alias domain must route "
                  & "WebFinger to this Dasyure instance.</p>"
                  & "<div class=""xeno-alias-controls"">"
                  & "<div class=""ui input"">"
                  & "<input id=""xeno-alias-input"" type=""text"""
                  & " autocomplete=""off"" placeholder=""@" & UID
                  & "@example.org"" maxlength=""320""></div>"
                  & "<button type=""button"" class=""ui labeled icon button "
                  & "xeno-alias-add""><i class=""plus icon""></i>Add"
                  & "</button></div>"
                  & "<div class=""ui message xeno-alias-result"" hidden>"
                  & "</div>");
               Dasyure_Page.Add (Page, Webfinger_Aliases_HTML (User));
            when Dasyure_UI_Panels.Identity =>
               Dasyure_Page.Add
                 (Page,
                  "<h3 class=""ui dividing header"">"
                  & "<i class=""key icon""></i>"
                  & "<span class=""content"">Password</span></h3>"
                  & "<div class=""field""><label>New password</label>"
                  & "<input type=""password"" name=""passwd1"" value="""">"
                  & "</div>"
                  & "<div class=""field"">"
                  & "<label>Repeat new password</label>"
                  & "<input type=""password"" name=""passwd2"" value="""">"
                  & "</div>");
         end case;
      end Add_Panel;

   begin
      declare
         procedure Content (Page : in out Dasyure_Page.Page) is
         begin
            Dasyure_Page.Add
              (Page, "<section class=""ui basic segment xeno-settings"">"
               & "<form id=""xeno-settings-form"" class=""ui form"""
               & " autocomplete=""off"" method=""post"""
               & " enctype=""multipart/form-data"" action=""" & Action & """"
               & " data-panel=""" & Dasyure_UI_Panels.Layout (Which).Slug.all
               & """>"
               & "<div class=""xeno-settings-head""><h2 class=""ui header"">"
               & "<i class=""sliders horizontal icon""></i>"
               & "<span class=""content"">"
               & Dasyure_UI_Panels.Layout (Which).Label.all
               & "<div class=""sub header"">@" & UID & "@"
               & Host & "</div></span></h2>"
               & "</div>");
            if Which = Dasyure_UI_Panels.Identity then
               Dasyure_Page.Add
                 (Page,
                  "<div class=""ui tiny basic label xeno-build-info"">"
                  & "<i class=""code branch icon""></i>Version <strong>"
                  & HTML_String (Dasyure_Version.Product_Token)
                  & "</strong> &middot; commit <code>"
                  & HTML_String (Dasyure_Version.Build) & "</code></div>");
            end if;
            Dasyure_Page.Add (Page, "<div class=""xeno-settings-panel"">");
            Add_Panel (Page);
            Dasyure_Page.Add
              (Page,
               "</div>"
               & "<div class=""xeno-settings-actions"">"
               & "<div class=""ui message xeno-settings-result"" hidden>"
               & "</div>"
               & "<button type=""submit"" class=""ui primary labeled icon "
               & "button""><i class=""save icon""></i>Save changes</button>"
               & "</div>"
               & "</form>");
            if Which = Dasyure_UI_Panels.Identity then
               Dasyure_Page.Add
                 (Page,
                  "<div class=""xeno-advanced-tools"">"
                  & "<section class=""xeno-csv-card"">"
                  & "<div class=""header""><i class=""people arrows icon""></i> "
                  & "Resettling</div>"
                  & "<p class=""hint"">Recover the account's previous "
                  & "identity, then announce it again to remote instances.</p>"
                  & "<div class=""xeno-resettling-grid"">"
                  & "<div class=""xeno-resettling-step"">"
                  & "<h4 class=""ui header"">Export identity</h4>"
                  & "<p>Download the private and public key pair. Keep this "
                  & "file secret: it can be used to impersonate the account."
                  & "</p>"
                  & "<a class=""ui fluid labeled icon button"" href="""
                  & Resettle & "/key""><i class=""download icon""></i>"
                  & "Download key.json</a></div>"
                  & "<div class=""xeno-resettling-step"">"
                  & "<h4 class=""ui header"">Import previous identity</h4>"
                  & "<p>Replace this account's key pair with the one exported "
                  & "from its previous installation. After validation, Dasyure "
                  & "immediately sends the usual idempotent Follow and repair "
                  & "to every contact.</p>"
                  & "<form method=""post"" enctype=""multipart/form-data"""
                  & " action=""" & Resettle & "/key"">"
                  & "<div class=""field""><label>Identity file</label>"
                  & "<input type=""file"" name=""key_json"""
                  & " accept=""application/json,.json"" required></div>"
                  & "<button type=""submit"" class=""ui orange fluid labeled "
                  & "icon button""><i class=""upload icon""></i>"
                  & "Import key and resettle</button></form></div></div>"
                  & "<p class=""hint"">Remote instances verify the restored "
                  & "identity through WebFinger and decide how to proceed."
                  & "</p>");
               Dasyure_Page.Add (Page, Moving_HTML);
               Dasyure_Page.Add (Page, "</section></section></div>");
            end if;
            Dasyure_Page.Add
              (Page, "</section>");
         end Content;
         function Frame is new Settings_Frame (Content => Content);
      begin
         return Frame
           (User, Config, Which,
            "User Settings", "");
      end;
   end Settings_Page;

   function Instance_Profile_Page
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Is_Admin : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
   begin
      if not Is_Admin then
         Dasyure_Log.Debug_XULF
           (Context => "ui.instance-profile",
            Event   => "page-rejected",
            Reason  => "administrator-required",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Site    => "xulf-197d68fc-3fc3-446e-aa0e-df0a39d08ea6",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("action", "view-public-profile-editor")
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,action,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF, "text/plain");
      end if;

      declare
         UID     : constant String := HTML_String (To_String (User.UID));
         Host    : constant String := HTML_String (To_String (Config.Host));
         Actor   : constant String := HTML_String (To_String (User.Actor));
         Profile : constant Dasyure_Server_Config.Public_Profile :=
           Dasyure_Server_Config.Load_Public_Profile (Config);
         Raw_About : constant String := To_String (Profile.About);
         Raw_Email : constant String := To_String (Profile.Admin_Email);
         About : constant String :=
           HTML_String
             ((if Raw_About = ""
                  or else not
                    Dasyure_Greeting_Helpers.Description_Within_Limit
                      (Raw_About)
               then Dasyure_Greeting_Helpers.Default_About
               else Raw_About));
         Email : constant String :=
           HTML_String
             ((if Dasyure_Form_Helpers.Is_Email_Safe (Raw_Email)
               then Raw_Email
               else ""));
         procedure Content (Page : in out Dasyure_Page.Page) is
         begin
            Dasyure_Page.Add
              (Page, "<section class=""ui basic segment xeno-editor"">"
               & "<h1 class=""ui header""><i class=""home icon""></i>"
               & "<span class=""content"">Landing page"
               & "<span class=""sub header"">Public instance details</span>"
               & "</span></h1>"
               & "<p>These values are stored with the instance data and become "
               & "visible immediately. The read-only startup configuration is "
               & "left unchanged.</p>"
               & "<form class=""ui form"" method=""post"" action="""
               & Actor & "/admin/instance-setup"">"
               & "<div class=""field""><label>About this instance</label>"
               & "<textarea name=""instance_about"" rows=""8"" maxlength="""
               & Dasyure_Number_Format_Helpers.Natural_Image
                   (Dasyure_Greeting_Helpers.Max_Description_Length)
               & """ required>");
            Dasyure_Page.Add (Page, About);
            Dasyure_Page.Add
              (Page,
               "</textarea>"
               & "<div class=""ui pointing basic label"">Plain text, maximum "
               & "700 characters.</div></div>"
               & "<div class=""field""><label>Public contact email</label>"
               & "<input type=""email"" name=""instance_admin_email"""
               & " maxlength="""
               & Dasyure_Number_Format_Helpers.Natural_Image
                   (Dasyure_Form_Helpers.Max_Email_Length)
               & """ value=""" & Email & """ required></div>"
               & "<div class=""xeno-actions"">"
               & "<button type=""submit"" class=""ui primary labeled icon "
               & "button""><i class=""save icon""></i>Save landing details"
               & "</button><a class=""ui basic labeled icon button"" href=""/"">"
               & "<i class=""external alternate icon""></i>View public landing"
               & "</a></div></form></section>");
         end Content;
         function Frame is new Settings_Frame (Content => Content);
      begin
         return Frame
           (User, Config, Dasyure_UI_Panels.Instance,
            "Landing page", "<style>"
            & ".xeno-editor{border:1px solid #ddd!important;"
            & "box-shadow:none!important;}"
            & ".xeno-actions{display:flex;gap:.75rem;flex-wrap:wrap;"
            & "align-items:center;margin-top:1.25rem;}"
            & "</style>");
      end;
   end Instance_Profile_Page;

   function Save_Settings
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config;
      API_Mode : Boolean := False;
      Which    : Dasyure_UI_Panels.Form_Panel :=
        Dasyure_UI_Panels.Profile) return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      P      : constant Dasyure_HTTP_Parameters.List := Dasyure_HTTP_Request.Parameters (Request);
      Path   : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
      Old_JSON : constant Dasyure_JSON.Value := Read (Read_File (Path));
      JSON   : Dasyure_JSON.Value := Read (Read_File (Path));
      Result : Dasyure_HTTP_Response.Data;

      --  Does this request own that subject?  One form used to carry
      --  every field, so writing them all back was right.  Ten pages
      --  each carry one group, and a checkbox that is simply not on
      --  the page looks exactly like a checkbox somebody unticked --
      --  so saving the profile would have switched off every setting
      --  on the other nine.  The panel comes from the address the
      --  browser posted to, which the router already resolved.
      --
      --  API_Mode still carries everything, and still means everything.
      function Owns (Subject : Dasyure_UI_Panels.Form_Panel)
        return Boolean
      is (API_Mode or else Which = Subject);

      procedure Set_String (Param, Field : String) is
      begin
         if Dasyure_HTTP_Parameters.Exist (P, Param) then
            Dasyure_JSON.Set_Field (JSON, Field, Dasyure_HTTP_Parameters.Get (P, Param));
         end if;
      end Set_String;

      procedure Set_String_Default
        (Param, Field, Default : String)
      is
      begin
         if Dasyure_HTTP_Parameters.Exist (P, Param) then
            Dasyure_JSON.Set_Field (JSON, Field, Dasyure_HTTP_Parameters.Get (P, Param));
         else
            Dasyure_JSON.Set_Field (JSON, Field, Default);
         end if;
      end Set_String_Default;

      procedure Set_Checkbox (Param, Field : String) is
      begin
         Dasyure_JSON.Set_Field (JSON, Field,
            Dasyure_HTTP_Parameters.Exist (P, Param)
            and then Dasyure_HTTP_Parameters.Get (P, Param) = "on");
      end Set_Checkbox;

      function Number_Param (Param : String) return Integer is
         Value : constant String := Dasyure_HTTP_Parameters.Get (P, Param);
      begin
         if Value = "" then
            return 0;
         end if;

         return Integer'Value (Value);
      exception
         when Constraint_Error =>
            return 0;
      end Number_Param;

      function Public_Field_Changed (Field : String) return Boolean is
         Old_Is_String : constant Boolean :=
           Dasyure_JSON.Kind (Old_JSON) = Dasyure_JSON.Object_Value
           and then Dasyure_JSON.Has_Field (Old_JSON, Field)
           and then Dasyure_JSON.Kind (Dasyure_JSON.Get (Old_JSON, Field))
             = Dasyure_JSON.String_Value;
         New_Is_String : constant Boolean :=
           Dasyure_JSON.Kind (JSON) = Dasyure_JSON.Object_Value
           and then Dasyure_JSON.Has_Field (JSON, Field)
           and then Dasyure_JSON.Kind (Dasyure_JSON.Get (JSON, Field))
             = Dasyure_JSON.String_Value;
      begin
         if not Old_Is_String and then not New_Is_String then
            return False;
         end if;

         if Old_Is_String /= New_Is_String then
            return True;
         end if;

         if String'(Dasyure_JSON.Get (Dasyure_JSON.Get (Old_JSON, Field)))
           /= String'(Dasyure_JSON.Get (Dasyure_JSON.Get (JSON, Field)))
         then
            return True;
         end if;

         return False;
      end Public_Field_Changed;

      function Should_Publish_Actor_Update return Boolean is
      begin
         return Public_Field_Changed ("header")
           or else Public_Field_Changed ("avatar")
           or else Public_Field_Changed ("name")
           or else Public_Field_Changed ("bio")
           or else Public_Field_Changed ("alias")
           or else Public_Field_Changed ("alias_raw")
           or else Public_Field_Changed ("metadata")
           or else Public_Field_Changed ("latitude")
           or else Public_Field_Changed ("longitude")
           or else Boolean_Field (Old_JSON, "indexable")
             /= Boolean_Field (JSON, "indexable");
      end Should_Publish_Actor_Update;

      function Param_Safe (Param : String) return Boolean is
         Value : constant String := Dasyure_HTTP_Parameters.Get (P, Param);
      begin
         if Param = "name" then
            return Dasyure_Form_Helpers.Is_Display_Name_Safe (Value);
         elsif Param = "bio" then
            return Dasyure_Form_Helpers.Is_Bio_Safe (Value);
         elsif Param = "metadata" then
            return Dasyure_Form_Helpers.Is_Metadata_Block_Safe (Value);
         elsif Param = "avatar" or else Param = "header" then
            return Dasyure_Form_Helpers.Is_Profile_URL_Safe (Value);
         elsif Param = "post_langs"
           or else Param = "only_langs"
         then
            return Dasyure_Form_Helpers.Is_Language_List_Safe (Value);
         elsif Param = "latitude"
           or else Param = "longitude"
         then
            return Dasyure_Form_Helpers.Is_Short_Setting_Safe (Value);
         elsif Param = "purge_days" then
            return Dasyure_Form_Helpers.Is_Natural_Number_Safe (Value);
         elsif Param = "passwd1" or else Param = "passwd2" then
            return Dasyure_Form_Helpers.Is_Password_Safe (Value);
         end if;

         return True;
      end Param_Safe;

      function Settings_Input_Safe return Boolean is
         function Check (Param : String) return Boolean is
         begin
            if Dasyure_HTTP_Parameters.Exist (P, Param)
              and then not Param_Safe (Param)
            then
               Dasyure_Log.Error_XULF
                 (Context => "ui.settings",
                  Event   => "rejected",
                  Reason  => "unsafe-parameter",
                  File    => "src/ui/dasyure_ui.adb",
                  Line    => 1130,
                  Site    => "xulf-b179bd3c-2441-4cdf-bde4-c363acb30f55",
                  Extra   =>
                    Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("param", Param)
                    & Dasyure_Log.Field ("retry", "false"));
               return False;
            end if;

            return True;
         end Check;
      begin
         return Check ("name")
           and then Check ("bio")
           and then Check ("metadata")
           and then Check ("avatar")
           and then Check ("header")
           and then Check ("post_langs")
           and then Check ("only_langs")
           and then Check ("latitude")
           and then Check ("longitude")
           and then Check ("purge_days")
           and then Check ("passwd1")
           and then Check ("passwd2");
      end Settings_Input_Safe;
   begin
      if not Settings_Input_Safe then
         if API_Mode then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "{""error"":""bad_request""}" & ASCII.LF,
               "application/json");
         end if;

         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
      end if;

      if Owns (Dasyure_UI_Panels.Profile) then
         Set_String ("name", "name");
         Set_String ("bio", "bio");
         Set_String ("metadata", "metadata");
      end if;

      if Owns (Dasyure_UI_Panels.Profile) then
         Set_String ("avatar", "avatar");
         Set_String ("header", "header");
      end if;

      if Owns (Dasyure_UI_Panels.Languages) then
         Set_String ("post_langs", "post_langs");
         Set_String ("only_langs", "only_langs");
      end if;

      if Owns (Dasyure_UI_Panels.Location) then
         --  Default-on-absence: only the page that carries them may
         --  say they are gone.
         Set_String_Default ("latitude", "latitude", "");
         Set_String_Default ("longitude", "longitude", "");
      end if;

      if Owns (Dasyure_UI_Panels.Publishing)
        and then not Dasyure_HTTP_Parameters.Exist (P, "profile_via_api")
      then
         if Dasyure_HTTP_Parameters.Exist (P, "cw")
           and then Dasyure_HTTP_Parameters.Get (P, "cw") = "on"
         then
            JSON := Dasyure_JSON.With_Field (JSON, "cw", Dasyure_JSON.Create ("open"));
         else
            JSON := Dasyure_JSON.With_Field (JSON, "cw", Dasyure_JSON.Create (""));
         end if;
         if Dasyure_HTTP_Parameters.Exist (P, "quote_policy") then
            Dasyure_JSON.Set_Field
              (JSON, "quote_policy",
               Dasyure_Quote_Helpers.Name_Of
                 (Dasyure_Quote_Helpers.Policy_Of
                    (Dasyure_HTTP_Parameters.Get (P, "quote_policy"))));
         end if;
      end if;

      if Owns (Dasyure_UI_Panels.Retention)
        and then Dasyure_HTTP_Parameters.Exist (P, "purge_days")
      then
         Dasyure_JSON.Set_Field (JSON, "purge_days", Number_Param ("purge_days"));
      end if;

      if Which = Dasyure_UI_Panels.Retention
        and then not API_Mode
        and then Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account))
      then
         for Item in Dasyure_Account_Expiry.Rule loop
            declare
               Param : constant String :=
                 (case Item is
                    when Dasyure_Account_Expiry.Inactivity =>
                      "expiry_inactive_days",
                    when Dasyure_Account_Expiry.Incomplete_Profile =>
                      "expiry_profile_days");
               Value : constant Integer := Number_Param (Param);
            begin
               if Dasyure_HTTP_Parameters.Exist (P, Param)
                 and then Value in 0 .. Dasyure_Account_Expiry.Max_Days
                 and then not Dasyure_Account_Expiry.Save (Config, Item, Value)
               then
                  Dasyure_Log.Error_XULF
                    (Context => "ui.settings",
                     Event   => "save-failed",
                     Reason  => "account-expiry-not-saved",
                     File    => "src/ui/dasyure_ui.adb",
                     Line    => 1,
                     Extra   =>
                       Dasyure_Log.Field ("field", Param)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields => "field,retry");
               end if;
            end;
         end loop;
      end if;

      --  Every one of these is destructive when absent: an unticked box
      --  is not submitted at all, so silence has to mean False -- and
      --  it only may, on the page that shows them.
      if Owns (Dasyure_UI_Panels.Publishing) then
         Set_Checkbox ("auto_boost", "auto_boost");
         Set_Checkbox ("repair_follows", "repair_follows");
      end if;

      if Owns (Dasyure_UI_Panels.Followers_Policy) then
         Set_Checkbox ("drop_dm_from_unknown", "drop_dm_from_unknown");
         Set_Checkbox
           ("disable_follow_maturity_gate", "disable_follow_maturity_gate");
         if not Dasyure_HTTP_Parameters.Exist (P, "profile_via_api") then
            Set_Checkbox ("approve_followers", "approve_followers");
         end if;
      end if;

      if Owns (Dasyure_UI_Panels.Account)
        and then not Dasyure_HTTP_Parameters.Exist (P, "profile_via_api")
      then
         Set_Checkbox ("bot", "bot");
         Set_Checkbox ("private", "private");
         Set_Checkbox ("indexable", "indexable");
      end if;

      if Owns (Dasyure_UI_Panels.Profile)
        and then Dasyure_HTTP_Parameters.Exist (P, "avatar_delete")
        and then Dasyure_HTTP_Parameters.Get (P, "avatar_delete") = "on"
      then
         JSON := Dasyure_JSON.With_Field (JSON, "avatar", Dasyure_JSON.Create (""));
      end if;

      if Owns (Dasyure_UI_Panels.Profile)
        and then Dasyure_HTTP_Parameters.Exist (P, "header_delete")
        and then Dasyure_HTTP_Parameters.Get (P, "header_delete") = "on"
      then
         JSON := Dasyure_JSON.With_Field (JSON, "header", Dasyure_JSON.Create (""));
      end if;

      --  The two file fields of the profile page were sent and never
      --  read: choosing a new avatar or header saved the page and kept
      --  the old picture.  They are stored the way a Mastodon client's
      --  upload is, and the picture is the one just chosen.  The files
      --  arrive on disk, so there is no body to read them from.
      if Owns (Dasyure_UI_Panels.Profile) then
         for Upload in 1 .. 2 loop
            declare
               Field : constant String :=
                 (if Upload = 1 then "avatar_file" else "header_file");
               Key   : constant String :=
                 (if Upload = 1 then "avatar" else "header");
            begin
               if Dasyure_MastoAPI.Profile_Image_Upload_Exists
                 (Request, "", Field)
               then
                  declare
                     URL : constant String :=
                       Dasyure_MastoAPI.Store_Profile_Image
                         (Request, "", User, Field);
                  begin
                     if URL = "" then
                        return Dasyure_HTTP_Response.Acknowledge
                          (Dasyure_HTTP_Messages.S400,
                           "The " & (if Upload = 1 then "avatar" else "header")
                           & " image was refused: it must be an image file"
                           & " of at most"
                           & Natural'Image
                               (Dasyure_Form_Helpers.Max_Profile_Image_Bytes
                                / (1_024 * 1_024))
                           & " MiB." & ASCII.LF,
                           "text/plain");
                     end if;
                     JSON := Dasyure_JSON.With_Field
                       (JSON, Key, Dasyure_JSON.Create (URL));
                  end;
               end if;
            end;
         end loop;
      end if;

      Write_File
        (Path, Dasyure_JSON.Write (JSON) & ASCII.LF);
      if Should_Publish_Actor_Update then
         declare
            Updated_User : Dasyure_Storage.User;
         begin
            if Dasyure_Storage.Open_User
              (Config, To_String (User.UID), Updated_User)
            then
               if not Dasyure_Queue.Enqueue_Actor_Update
                 (Config, Updated_User)
               then
                  Dasyure_Log.Error_XULF
                    (Context => "ui.settings",
                     Event   => "enqueue-failed",
                     Reason  => "actor-update-enqueue-failed",
                     File    => "src/ui/dasyure_ui.adb",
                     Line    => 1247,
                     Extra =>
                       Dasyure_Log.Field
                         ("uid", To_String (User.UID))
                       & Dasyure_Log.Field ("action", "actor-update")
                       & Dasyure_Log.Field ("retry", "false"));
               end if;
            else
               Dasyure_Log.Error_XULF
                 (Context => "ui.settings",
                  Event   => "reopen-failed",
                  Reason  => "actor-update-user-reopen-failed",
                  File    => "src/ui/dasyure_ui.adb",
                  Line    => 1260,
                  Extra =>
                    Dasyure_Log.Field ("uid", To_String (User.UID))
                    & Dasyure_Log.Field ("action", "actor-update")
                    & Dasyure_Log.Field ("retry", "false"));
            end if;
         end;

         if not Dasyure_Storage.Enqueue_Verify_Links (User) then
            Dasyure_Log.Error_XULF
              (Context => "ui.settings",
               Event   => "enqueue-failed",
               Reason  => "verify-links-enqueue-failed",
               File    => "src/ui/dasyure_ui.adb",
               Line    => 1274,
               Extra =>
                 Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("action", "verify-links")
                 & Dasyure_Log.Field ("retry", "false"));
         end if;
      end if;

      if API_Mode then
         return Dasyure_HTTP_Response.Build ("application/json", "{""ok"":true}");
      else
         Result := Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S303, "", "text/plain");
         Dasyure_HTTP_Response.Set_Location
           (Result, To_String (User.Actor) & "/admin/user-setup");
         return Result;
      end if;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.settings",
            Event   => "failed",
            Reason  => "settings-update-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1296,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500,
            "cannot update user settings" & ASCII.LF,
            "text/plain");
   end Save_Settings;

   function Save_Instance_Profile
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      Check : constant Dasyure_HTTP_In_Helpers.Inbound_Check_Result :=
        Dasyure_HTTP_In_Boundary.Check_Request_Body
          (Request,
           Dasyure_HTTP_In_Helpers.Form_Request,
           "ui.instance-profile",
           "presentation",
           Allow_Empty => False);
      P : constant Dasyure_HTTP_Parameters.List := Dasyure_HTTP_Request.Parameters (Request);
      Is_Admin : constant Boolean :=
        Dasyure_Instance_Health_Helpers.Is_Instance_Admin
          (To_String (User.UID), To_String (Config.Admin_Account));
   begin
      if not Is_Admin then
         Dasyure_Log.Debug_XULF
           (Context => "ui.instance-profile",
            Event   => "save-rejected",
            Reason  => "administrator-required",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1910,
            Site    => "xulf-68a6c51b-3150-4f1d-87fb-f8a2bb51388d",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("action", "save-public-profile")
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "uid,action,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S403, "forbidden" & ASCII.LF, "text/plain");
      end if;

      if not Dasyure_HTTP_In_Helpers.Inbound_Accepted (Check)
        or else not Dasyure_HTTP_Parameters.Exist (P, "instance_about")
        or else not Dasyure_HTTP_Parameters.Exist (P, "instance_admin_email")
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
      end if;

      declare
         About : constant String :=
           Dasyure_HTTP_Parameters.Get (P, "instance_about");
         Admin_Email : constant String :=
           Dasyure_HTTP_Parameters.Get (P, "instance_admin_email");
         Input_OK : constant Boolean :=
           Dasyure_Form_Helpers.Is_Text_Safe
             (About,
              Dasyure_Greeting_Helpers.Max_Description_Length,
              Allow_Line_Breaks => True)
           and then Dasyure_Form_Helpers.Is_Email_Safe (Admin_Email);
         Saved : Boolean := False;
      begin
         if not Input_OK then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "bad request" & ASCII.LF, "text/plain");
         end if;

         Saved := Dasyure_Server_Config.Save_Public_Profile
           (Config, About, Admin_Email);
         Dasyure_Log.Debug_XULF
           (Context => "ui.instance-profile",
            Event   => (if Saved then "saved" else "save-failed"),
            Reason  =>
              (if Saved then "public-profile-written"
               else "public-profile-overlay-write-failed"),
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1955,
            Site    => "xulf-07fc974a-00ba-42dd-ad9c-9c993ad85ac2",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field ("action", "save-public-profile")
              & Dasyure_Log.Field
                  ("about-bytes", Natural'Image (About'Length))
              & Dasyure_Log.Field
                  ("email-bytes", Natural'Image (Admin_Email'Length))
              & Dasyure_Log.Field
                  ("max-about-bytes",
                   Positive'Image
                     (Dasyure_Greeting_Helpers.Max_Description_Length))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "uid,action,about-bytes,email-bytes,max-about-bytes,retry");

         if not Saved then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500,
               "cannot update landing details" & ASCII.LF,
               "text/plain");
         end if;

         declare
            Result : Dasyure_HTTP_Response.Data := Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S303, "", "text/plain");
            Target : constant String :=
              To_String (User.Actor) & "/admin/instance-setup";
         begin
            Dasyure_HTTP_Response.Set_Location (Result, Target);
            return Result;
         end;
      end;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.instance-profile",
            Event   => "save-failed",
            Reason  => "instance-profile-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1989,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("action", "save-public-profile")
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500,
            "cannot update landing details" & ASCII.LF,
            "text/plain");
   end Save_Instance_Profile;

   --  An address (@name@host) or a URL, as the actor it names; Status
   --  is the WebFinger's.
   function Resolve_Account
     (Config : Dasyure_Server_Config.Server_Config;
      Raw    : String;
      Status : out Integer) return String
   is
      Actor : Unbounded_String;
      WF_UID : Unbounded_String;
   begin
      Status := Dasyure_S2S_HTTP.Webfinger_Request
        (Config, Ada.Strings.Fixed.Trim (Raw, Ada.Strings.Both), Actor, WF_UID);
      return (if Status in 200 .. 299 then To_String (Actor) else "");
   exception
      when others =>
         Status := 0;
         return "";
   end Resolve_Account;

   function Identity_Panel (User : Dasyure_Storage.User) return String is
     (To_String (User.Actor) & "/admin/settings/"
      & Dasyure_UI_Panels.Layout (Dasyure_UI_Panels.Identity).Slug.all);

   function Plain_Answer
     (Code : Dasyure_HTTP_Messages.Status_Code; Text : String)
      return Dasyure_HTTP_Response.Data is
     (Dasyure_HTTP_Response.Acknowledge (Code, Text & ASCII.LF, "text/plain"));

   function Back_To_Identity (User : Dasyure_Storage.User)
     return Dasyure_HTTP_Response.Data
   is
      Result : Dasyure_HTTP_Response.Data :=
        Dasyure_HTTP_Response.Acknowledge
          (Dasyure_HTTP_Messages.S303, Identity_Panel (User),
           "text/html; charset=utf-8");
   begin
      Dasyure_HTTP_Response.Set_Location (Result, Identity_Panel (User));
      return Result;
   end Back_To_Identity;

   function Set_Linked_Account
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      P : constant Dasyure_HTTP_Parameters.List :=
        Dasyure_HTTP_Request.Parameters (Request);
      Raw : constant String :=
        Ada.Strings.Fixed.Trim
          (Dasyure_HTTP_Parameters.Get (P, "account"), Ada.Strings.Both);
      Status : Integer := 200;
      Actor  : constant String :=
        (if Raw = "" then "" else Resolve_Account (Config, Raw, Status));
      Updated : Dasyure_Storage.User;
   begin
      if Raw /= "" and then Actor = "" then
         return Plain_Answer
           (Dasyure_HTTP_Messages.S400, "account not found: " & Raw);
      elsif Actor = To_String (User.Actor) then
         return Plain_Answer
           (Dasyure_HTTP_Messages.S400, "an account is not its own alias");
      end if;
      if not Dasyure_Storage.Set_User_Alias (User, Actor, Raw)
        or else not Dasyure_Storage.Open_User
          (Config, To_String (User.UID), Updated)
        or else not Dasyure_Queue.Enqueue_Actor_Update (Config, Updated)
      then
         return Plain_Answer
           (Dasyure_HTTP_Messages.S500, "cannot save the linked account");
      end if;
      return Back_To_Identity (User);
   end Set_Linked_Account;

   function Move_Account
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      P : constant Dasyure_HTTP_Parameters.List :=
        Dasyure_HTTP_Request.Parameters (Request);
      Raw : constant String :=
        Ada.Strings.Fixed.Trim
          (Dasyure_HTTP_Parameters.Get (P, "account"), Ada.Strings.Both);
      Status : Integer := 0;
      Actor  : constant String :=
        (if Raw = "" then "" else Resolve_Account (Config, Raw, Status));
   begin
      if Dasyure_HTTP_Parameters.Get (P, "confirm") /= "yes" then
         return Plain_Answer
           (Dasyure_HTTP_Messages.S400, "the move was not confirmed");
      elsif Actor = "" then
         return Plain_Answer
           (Dasyure_HTTP_Messages.S400, "account not found: " & Raw);
      elsif Actor = To_String (User.Actor) then
         return Plain_Answer
           (Dasyure_HTTP_Messages.S400, "an account cannot move to itself");
      elsif not Dasyure_Queue.Migrate_Account (Config, User, Actor) then
         return Plain_Answer
           (Dasyure_HTTP_Messages.S409,
            "the move was refused: the new account has to name this one "
            & "as also known as, and an account moves once");
      end if;
      return Back_To_Identity (User);
   end Move_Account;

   function Export_Resettling_Key
     (User   : Dasyure_Storage.User;
      Config : Dasyure_Server_Config.Server_Config) return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;

      function Resolve_Secret return String is
         From_Wallet : constant String :=
           Dasyure_Signing_Keystore.Secret_Key
             (Config, To_String (User.UID));
      begin
         if From_Wallet /= "" then
            return From_Wallet;
         end if;

         -- Fallback for an account not migrated to the encrypted
         -- keystore yet (key.json still present until the next
         -- `dasyure upgrade`).
         declare
            Path : constant String :=
              Ada.Directories.Compose
                (To_String (User.Basedir), "key.json");
         begin
            return String_Field
              (Read (Read_File (Path)), "secret");
         end;
      end Resolve_Secret;

      Secret : constant String := Resolve_Secret;
      Keys   : Dasyure_JSON.Value := Create_Object;
      Data   : Unbounded_String;
      Result : Dasyure_HTTP_Response.Data;
   begin
      if Secret = "" or else User.Public_Key_Pem = Null_Unbounded_String then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "cannot export identity" & ASCII.LF, "text/plain");
      end if;

      Dasyure_JSON.Set_Field (Keys, "secret", Secret);
      Dasyure_JSON.Set_Field (Keys, "public", To_String (User.Public_Key_Pem));
      Data := To_Unbounded_String (Write (Keys));

      if Ada.Strings.Unbounded.Length (Data) > Max_Key_JSON_Length then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "cannot export identity" & ASCII.LF, "text/plain");
      end if;

      Result := Dasyure_HTTP_Response.Build ("application/json", To_String (Data));
      Dasyure_HTTP_Response.Add_Header
        (Result, "Content-Disposition", "attachment; filename=""key.json""");
      return Result;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.resettling",
            Event   => "failed",
            Reason  => "identity-export-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("private-key-logged", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "cannot export identity" & ASCII.LF, "text/plain");
   end Export_Resettling_Key;

   function Import_Resettling_Key
     (Request : Dasyure_HTTP_Request.Data;
      User    : Dasyure_Storage.User;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      Attachments : constant Dasyure_HTTP_Attachments.List :=
        Dasyure_HTTP_Request.Attachments (Request);
      Source : Unbounded_String;
      Secret : Unbounded_String;
      Public : Unbounded_String;
      Normalized_Secret : Unbounded_String;
      Normalized_Public : Unbounded_String;
      Secret_Status : Dasyure_PEM_Helpers.PEM_Check_Result;
      Public_Status : Dasyure_PEM_Helpers.PEM_Check_Result;

      function Uploaded_Path return String is
      begin
         for Index in 1 .. Dasyure_HTTP_Attachments.Count (Attachments) loop
            declare
               Item : constant Dasyure_HTTP_Attachments.Element :=
                 Dasyure_HTTP_Attachments.Get (Attachments, Index);
            begin
               if Dasyure_HTTP_Attachments.Content_Id (Item) = "key_json" then
                  return Dasyure_HTTP_Attachments.Local_Filename (Item);
               end if;
            end;
         end loop;
         if Dasyure_HTTP_Attachments.Count (Attachments) = 1 then
            return Dasyure_HTTP_Attachments.Local_Filename
              (Dasyure_HTTP_Attachments.Get (Attachments, 1));
         end if;
         return "";
      end Uploaded_Path;

      Path : constant String := Uploaded_Path;
      Result : Dasyure_HTTP_Response.Data :=
        Dasyure_HTTP_Response.Acknowledge (Dasyure_HTTP_Messages.S303, "", "text/plain");
   begin
      if Path = ""
        or else not Dasyure_FS.Exists (Path)
        or else Dasyure_FS.Size (Path) = 0
        or else Dasyure_FS.Size (Path) >
          Ada.Directories.File_Size (Max_Key_JSON_Length)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "invalid identity file" & ASCII.LF, "text/plain");
      end if;

      Source := To_Unbounded_String (Read_File (Path));
      declare
         Keys : constant Dasyure_JSON.Value := Read (To_String (Source));
      begin
         if Dasyure_JSON.Kind (Keys) /= Dasyure_JSON.Object_Value
           or else not Dasyure_JSON.Has_Field (Keys, "secret")
           or else not Dasyure_JSON.Has_Field (Keys, "public")
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "invalid identity file" & ASCII.LF, "text/plain");
         end if;
         Secret := To_Unbounded_String (String_Field (Keys, "secret"));
         Public := To_Unbounded_String (String_Field (Keys, "public"));
      end;

      Secret_Status := Dasyure_PEM_Boundary.Normalize_Private_Key_PEM
        (To_String (Secret), Normalized_Secret);
      Public_Status := Dasyure_PEM_Boundary.Normalize_Public_Key_PEM
        (To_String (Public), Normalized_Public);

      if not Dasyure_PEM_Helpers.PEM_Accepted (Secret_Status) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "invalid private identity key" & ASCII.LF,
            "text/plain");
      elsif not Dasyure_PEM_Helpers.PEM_Accepted (Public_Status) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "invalid public identity key" & ASCII.LF,
            "text/plain");
      elsif not Dasyure_PEM_Boundary.Key_Pair_Matches
        (To_String (Normalized_Secret), To_String (Normalized_Public))
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "identity key pair does not match" & ASCII.LF,
            "text/plain");
      end if;

      if not Dasyure_Signing_Keystore.Replace_Wallet
        (Config, To_String (User.UID), To_String (Normalized_Secret))
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "cannot store identity key" & ASCII.LF,
            "text/plain");
      end if;

      declare
         User_JSON_Path : constant String :=
           Ada.Directories.Compose (To_String (User.Basedir), "user.json");
         User_Config : Dasyure_JSON.Value :=
           Read (Read_File (User_JSON_Path));
      begin
         Dasyure_JSON.Set_Field (User_Config, "public_key", To_String (Normalized_Public));
         if not Dasyure_FS.Write_Text_File_Under
           (To_String (User.Basedir), User_JSON_Path,
            Write (User_Config))
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "cannot store identity key" & ASCII.LF,
               "text/plain");
         end if;
      end;

      if not Dasyure_Queue.Resettle_Contacts (Config, User) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "identity restored; cannot queue resettling"
            & ASCII.LF, "text/plain");
      end if;

      Dasyure_Log.Debug_XULF
        (Context => "ui.resettling",
         Event   => "completed",
         Reason  => "identity-imported-and-contacts-queued",
         File    => "src/ui/dasyure_ui.adb",
         Line    => 1,
         Site    => "xulf-1f913526-76bd-4dc2-b17d-2171a6803e88",
         Extra   =>
           Dasyure_Log.Field ("action", "import-key-and-resettle")
           & Dasyure_Log.Field ("uid", To_String (User.UID))
           & Dasyure_Log.Field ("actor", To_String (User.Actor))
           & Dasyure_Log.Field ("private-key-logged", "false")
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,uid,actor,private-key-logged,retry");

      Dasyure_HTTP_Response.Set_Location
        (Result, To_String (User.Actor) & "/admin/user-setup/advanced");
      return Result;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "ui.resettling",
            Event   => "failed",
            Reason  => "identity-import-exception",
            File    => "src/ui/dasyure_ui.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("private-key-logged", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S400, "invalid identity file" & ASCII.LF, "text/plain");
   end Import_Resettling_Key;

   function Static_Asset
     (Request : Dasyure_HTTP_Request.Data) return Dasyure_HTTP_Response.Data
   is
      URI : constant String := Dasyure_HTTP_Request.URI (Request);
      --  URI is the decoded path without its query; the version marker
      --  lives in the raw target and must be read there.
      Raw_Target : constant String :=
        Dasyure_HTTP_Request.Request_Target (Request);
      Path_Only : constant String := Strip_Query (URI);

      function Versioned_Cache_Control return String is
      begin
         if Ada.Strings.Fixed.Index (Raw_Target, "?v=") /= 0
           or else Ada.Strings.Fixed.Index (Raw_Target, "&v=") /= 0
         then
            return "public, max-age=31536000, immutable";
         end if;
         return "public, max-age=3600";
      end Versioned_Cache_Control;

      function Static_Response
        (Root           : String;
         Relative       : String;
         Cache_Control  : String;
         Service_Worker : Boolean := False) return Dasyure_HTTP_Response.Data
      is
         Path : constant String := Root & "/" & Relative;
      begin
         if not Dasyure_FS.Exists_Under (Root, Path) then
            Dasyure_Log.Debug_XULF
              (Context => "ui.static_asset",
               Event   => "asset-rejected",
               Reason  => "file-not-found-under-static-root",
               File    => "src/ui/dasyure_ui.adb",
               Line    => 1758,
               Site    => "xulf-f34ac6b2-c598-44bb-871a-2f5d73d1e90a",
               Extra   =>
                 Dasyure_Log.Field ("action", "read-static-asset")
                 & Dasyure_Log.Field ("uri", URI)
                 & Dasyure_Log.Field ("relative", Relative)
                 & Dasyure_Log.Field ("root", Root)
                 & Dasyure_Log.Field ("file-path", Path)
                 & Dasyure_Log.Field ("exists", "false")
                 & Dasyure_Log.Field ("accepted", "false")
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uri,relative,root,file-path,exists,accepted,retry");
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
         end if;

         declare
            --  The server sends the file from disk: no whole copy on this
            --  task's secondary stack.
            Media_Type : constant String := Content_Type (Path);
            Size       : constant Natural := Dasyure_FS.Served_Size (Path);
            Result     : Dasyure_HTTP_Response.Data :=
              Dasyure_HTTP_Response.Build_File (Media_Type, Path, Size);
         begin
            Dasyure_HTTP_Response.Add_Header
              (Result, "Cache-Control", Cache_Control);
            if Service_Worker then
               Dasyure_HTTP_Response.Add_Header
                 (Result, "Service-Worker-Allowed", "/");
            end if;
            Dasyure_Log.Debug_XULF
              (Context => "ui.static_asset",
               Event   => "asset-ready",
               Reason  => "file-opened-under-static-root",
               File    => "src/ui/dasyure_ui.adb",
               Line    => 1785,
               Site    => "xulf-0e71d9c4-3f62-4915-badb-e5a82c140937",
               Extra   =>
                 Dasyure_Log.Field ("action", "read-static-asset")
                 & Dasyure_Log.Field ("uri", URI)
                 & Dasyure_Log.Field ("relative", Relative)
                 & Dasyure_Log.Field ("root", Root)
                 & Dasyure_Log.Field ("file-path", Path)
                 & Dasyure_Log.Field ("content-type", Media_Type)
                 & Dasyure_Log.Field ("response-bytes", Natural'Image (Size))
                 & Dasyure_Log.Field ("exists", "true")
                 & Dasyure_Log.Field ("accepted", "true")
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uri,relative,root,file-path,content-type,"
                 & "response-bytes,exists,accepted,retry");
            return Result;
         end;
      end Static_Response;
   begin
      if Path_Only = "/manifest.webmanifest" then
         return Static_Response
           (Ada.Directories.Full_Name (Dasyure_Static_Root),
            "manifest.webmanifest",
            "public, max-age=3600");
      elsif Path_Only = "/sw.js" then
         return Static_Response
           (Ada.Directories.Full_Name (Dasyure_Static_Root),
            "sw.js",
            "no-cache, no-store, must-revalidate",
            Service_Worker => True);
      elsif Starts_With (URI, Semantic_Static_Prefix) then
         declare
            Relative_With_Query : constant String :=
              URI (URI'First + Semantic_Static_Prefix'Length .. URI'Last);
            Relative : constant String := Strip_Query (Relative_With_Query);
         begin
            if Relative = "" or else Contains_Unsafe_Path (Relative) then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
            end if;

            return Static_Response
              (Ada.Directories.Full_Name (Semantic_Static_Root), Relative,
               Versioned_Cache_Control);
         end;
      elsif Starts_With (URI, Dasyure_Static_Prefix) then
         declare
            Relative_With_Query : constant String :=
              URI (URI'First + Dasyure_Static_Prefix'Length .. URI'Last);
            Relative : constant String := Strip_Query (Relative_With_Query);
         begin
            if Relative = "" or else Contains_Unsafe_Path (Relative) then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
            end if;

            return Static_Response
              (Ada.Directories.Full_Name (Dasyure_Static_Root), Relative,
               Versioned_Cache_Control);
         end;
      else
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "not found" & ASCII.LF, "text/plain");
      end if;
   end Static_Asset;
end Dasyure_UI;
