with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded;
with GNAT.MD5;
with Stabbypossum_Content_Type_Helpers;
with Stabbypossum_Fetch_Pool;
with Stabbypossum_FS;
with Stabbypossum_Log;
with Stabbypossum_Remote_Emoji_Helpers;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_String_Helpers;

package body Stabbypossum_Remote_Emoji_Content is
   use type Stabbypossum_JSON.Value_Kind;
   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;

   function Media_Type (URL : String) return String is
   begin
      return Stabbypossum_Content_Type_Helpers.Attachment_Media_Type (URL);
   end Media_Type;

   function ISO_UTC_Now return String is
      Image : constant String :=
        Ada.Calendar.Formatting.Image
          (Date                  => Ada.Calendar.Clock,
           Include_Time_Fraction => False,
           Time_Zone             => 0);
   begin
      return Image (Image'First .. Image'First + 9)
        & "T"
        & Image (Image'First + 11 .. Image'Last)
        & "Z";
   end ISO_UTC_Now;

   function Remote_Emoji_Registry_Path
     (Config : Stabbypossum_Server_Config.Server_Config) return String is
   begin
      return
        Ada.Directories.Compose
          (To_String (Config.Basedir), "remote-emojis.json");
   end Remote_Emoji_Registry_Path;

   function Remote_Emoji_Cache_Dir
     (Config : Stabbypossum_Server_Config.Server_Config) return String is
   begin
      return Ada.Directories.Compose (To_String (Config.Basedir), "emoji");
   end Remote_Emoji_Cache_Dir;

   function Remote_Emoji_Cache_File
     (URL          : String;
      Content_Type : String) return String
   is
      Ext : constant String :=
        Stabbypossum_Remote_Emoji_Helpers.Remote_Emoji_Cache_Extension
          (Content_Type);
   begin
      return "remote-emoji-" & GNAT.MD5.Digest (URL) & Ext;
   end Remote_Emoji_Cache_File;

   function Remote_Emoji_Public_URL
     (Config : Stabbypossum_Server_Config.Server_Config;
      Name   : String) return String
   is
   begin
      return To_String (Config.Baseurl) & "/emoji/" & Name;
   end Remote_Emoji_Public_URL;

   function Read_Remote_Emoji_Registry
     (Config : Stabbypossum_Server_Config.Server_Config) return Stabbypossum_JSON.Value
   is
      Path : constant String := Remote_Emoji_Registry_Path (Config);
   begin
      if not Stabbypossum_FS.Exists (Path) then
         return Create_Object;
      end if;

      declare
         Data : constant Stabbypossum_JSON.Value :=
           Read
             (Stabbypossum_FS.Read_Text_File_Under
                (To_String (Config.Basedir), Path));
      begin
         if Stabbypossum_JSON.Kind (Data) = Stabbypossum_JSON.Object_Value then
            return Data;
         end if;
      end;

      return Create_Object;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "remote_emoji.registry",
            Event   => "registry-read-failed",
            Reason  => "remote-emoji-registry-read-exception",
            File    => "src/activitypub/stabbypossum_remote_emoji_content.adb",
            Line    => 100,
            Extra   =>
              Stabbypossum_Log.Field ("action", "read-remote-emoji-registry")
              & Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "false"));
         return Create_Object;
   end Read_Remote_Emoji_Registry;

   function Remote_Emoji_Map
     (Config : Stabbypossum_Server_Config.Server_Config) return Stabbypossum_JSON.Value is
   begin
      return Read_Remote_Emoji_Registry (Config);
   end Remote_Emoji_Map;

   function Write_Remote_Emoji_Registry
     (Config : Stabbypossum_Server_Config.Server_Config;
      Data   : Stabbypossum_JSON.Value) return Boolean
   is
      Path : constant String := Remote_Emoji_Registry_Path (Config);
      Written : constant Boolean :=
        Stabbypossum_FS.Write_Exact_Text_File_Under
          (To_String (Config.Basedir),
           Path,
           Write (Data) & ASCII.LF);
   begin
      if not Written then
         Stabbypossum_Log.Error_XULF
           (Context => "remote_emoji.registry",
            Event   => "registry-write-failed",
            Reason  => "remote-emoji-registry-write-failed",
            File    => "src/activitypub/stabbypossum_remote_emoji_content.adb",
            Line    => 127,
            Extra   =>
              Stabbypossum_Log.Field ("action", "write-remote-emoji-registry")
              & Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("retry", "true"));
      end if;

      return Written;
   end Write_Remote_Emoji_Registry;

   function Remember_Remote_Emoji
     (Config       : Stabbypossum_Server_Config.Server_Config;
      Name         : String;
      Remote_URL   : String;
      Local_URL    : String;
      File_Name    : String;
      Content_Type : String) return Boolean
   is
      Data : Stabbypossum_JSON.Value := Read_Remote_Emoji_Registry (Config);
      Item : Stabbypossum_JSON.Value := Create_Object;
   begin
      if Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value then
         Data := Create_Object;
      end if;

      Stabbypossum_JSON.Set_Field (Item, "name", Name);
      Stabbypossum_JSON.Set_Field (Item, "url", Local_URL);
      Stabbypossum_JSON.Set_Field (Item, "remote_url", Remote_URL);
      Stabbypossum_JSON.Set_Field (Item, "file", File_Name);
      Stabbypossum_JSON.Set_Field (Item, "content_type", Content_Type);
      Stabbypossum_JSON.Set_Field (Item, "updated", ISO_UTC_Now);
      Stabbypossum_JSON.Set_Field (Data, Name, Item);

      return Write_Remote_Emoji_Registry (Config, Data);
   end Remember_Remote_Emoji;

   function Fetch_Remote_Emoji
     (Remote_URL : String) return Stabbypossum_S2S_HTTP.HTTP_Result is
   begin
      return Stabbypossum_S2S_HTTP.Plain_Get_Remote_Emoji (Remote_URL, 6.0);
   end Fetch_Remote_Emoji;

   --  The policy check, the cache file and the registry for an emoji
   --  already fetched: the registry is one file, so this part runs one
   --  emoji at a time even when the fetches ran together.
   function Store_Remote_Emoji
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Tag_Name   : String;
      Remote_URL : String;
      Result     : Stabbypossum_S2S_HTTP.HTTP_Result) return String
   is
      use Stabbypossum_Remote_Emoji_Helpers;
      Content_Type : constant String := To_String (Result.Content_Type);
      Payload_Text : constant String := To_String (Result.Payload);
      Check : constant Remote_Emoji_Check_Result :=
        Check_Remote_Emoji
          (Tag_Name, Remote_URL, Content_Type, Payload_Text'Length);
   begin
      if not Remote_Emoji_Accepted (Check) then
         Stabbypossum_Log.Debug_XULF
           (Context => "remote_emoji.cache",
            Event   => "rejected",
            Reason  => "remote-emoji-policy-rejected",
            File    => "src/activitypub/stabbypossum_remote_emoji_content.adb",
            Line    => 188,
            Site    => "xulf-11b17c20-1b9d-4a32-bbdb-1f3d6f2e2a89",
            Extra   =>
              Stabbypossum_Log.Field ("action", "cache-remote-emoji")
              & Stabbypossum_Log.Field ("emoji-name", Tag_Name)
              & Stabbypossum_Log.Field ("remote-url", Remote_URL)
              & Stabbypossum_Log.Field ("status", Result.Status)
              & Stabbypossum_Log.Field ("content-type", Content_Type)
              & Stabbypossum_Log.Field ("response-bytes", Payload_Text'Length)
              & Stabbypossum_Log.Field
                ("policy-status",
                 Remote_Emoji_Check_Status'Image (Check.Status))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,emoji-name,remote-url,status,content-type,"
              & "response-bytes,policy-status,retry");
         return "";
      end if;

      declare
         Dir       : constant String := Remote_Emoji_Cache_Dir (Config);
         File_Name : constant String :=
           Remote_Emoji_Cache_File (Remote_URL, Content_Type);
         Path      : constant String :=
           Ada.Directories.Compose (Dir, File_Name);
         Local_URL : constant String :=
           Remote_Emoji_Public_URL (Config, File_Name);
      begin
         if not Is_Remote_Emoji_Cache_Name (File_Name) then
            Stabbypossum_Log.Error_XULF
              (Context => "remote_emoji.cache",
               Event   => "cache-name-rejected",
               Reason  => "remote-emoji-cache-name-invalid",
               File    => "src/activitypub/stabbypossum_remote_emoji_content.adb",
               Line    => 237,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "cache-remote-emoji")
                 & Stabbypossum_Log.Field ("emoji-name", Tag_Name)
                 & Stabbypossum_Log.Field ("remote-url", Remote_URL)
                 & Stabbypossum_Log.Field ("cache-file", File_Name)
                 & Stabbypossum_Log.Field ("retry", "false"));
            return "";
         end if;

         if not Stabbypossum_FS.Exists (Path) then
            if not Stabbypossum_FS.Create_Path_Under
                (To_String (Config.Basedir), Dir)
              or else not Stabbypossum_FS.Write_Raw_File_Under
                (To_String (Config.Basedir),
                 Path,
                 Payload_Text,
                 Overwrite => False)
            then
               Stabbypossum_Log.Error_XULF
                 (Context => "remote_emoji.cache",
                  Event   => "cache-write-failed",
                  Reason  => "remote-emoji-cache-write-failed",
                  File    => "src/activitypub/stabbypossum_remote_emoji_content.adb",
                  Line    => 234,
                  Extra   =>
                    Stabbypossum_Log.Field ("action", "write-remote-emoji-cache")
                    & Stabbypossum_Log.Field ("emoji-name", Tag_Name)
                    & Stabbypossum_Log.Field ("remote-url", Remote_URL)
                    & Stabbypossum_Log.Field ("cache-path", Path)
                    & Stabbypossum_Log.Field ("retry", "true"));
               return "";
            end if;
         end if;

         if not Remember_Remote_Emoji
           (Config, Tag_Name, Remote_URL, Local_URL, File_Name, Content_Type)
         then
            return "";
         end if;

         Stabbypossum_Log.Debug_XULF
           (Context => "remote_emoji.cache",
            Event   => "cached",
            Reason  => "remote-emoji-cached",
            File    => "src/activitypub/stabbypossum_remote_emoji_content.adb",
            Line    => 256,
            Site    => "xulf-051c7d49-f5e8-41ff-b2de-20a6353753ad",
            Extra   =>
              Stabbypossum_Log.Field ("action", "cache-remote-emoji")
              & Stabbypossum_Log.Field ("emoji-name", Tag_Name)
              & Stabbypossum_Log.Field ("remote-url", Remote_URL)
              & Stabbypossum_Log.Field ("local-url", Local_URL)
              & Stabbypossum_Log.Field ("cache-file", File_Name)
              & Stabbypossum_Log.Field ("content-type", Content_Type)
              & Stabbypossum_Log.Field ("response-bytes", Payload_Text'Length)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,emoji-name,remote-url,local-url,cache-file,"
              & "content-type,response-bytes,retry");
         return Local_URL;
      end;
   end Store_Remote_Emoji;

   function Cache_Remote_Emoji
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Tag_Name   : String;
      Remote_URL : String) return String is
   begin
      return Store_Remote_Emoji
        (Config, Tag_Name, Remote_URL, Fetch_Remote_Emoji (Remote_URL));
   end Cache_Remote_Emoji;

   function Import_Remote_Emoji_Tags
     (Config : Stabbypossum_Server_Config.Server_Config;
      Object : Stabbypossum_JSON.Value) return Stabbypossum_JSON.Value
   is
      use Stabbypossum_Remote_Emoji_Helpers;

      --  A tag to fetch: picked first, fetched with the others in the
      --  pool, then stored and written back one at a time, in order.
      type Slot is record
         Tag_Index  : Positive := 1;
         Tag_Name   : Unbounded_String;
         Remote_URL : Unbounded_String;
         Result     : Stabbypossum_S2S_HTTP.HTTP_Result;
      end record;
      Slots : array (1 .. Max_Remote_Emoji_Tags_Per_Object) of Slot;
      Picked : Natural := 0;

      procedure Fetch (Index : Positive) is
      begin
         Slots (Index).Result :=
           Fetch_Remote_Emoji (To_String (Slots (Index).Remote_URL));
      end Fetch;

      Result : Stabbypossum_JSON.Value := Object;
      Tags   : Stabbypossum_JSON.Value;
      New_Tags : Stabbypossum_JSON.Value := Create_Array;
      Changed : Boolean := False;
   begin
      if Stabbypossum_JSON.Kind (Result) /= Stabbypossum_JSON.Object_Value
        or else not Stabbypossum_JSON.Has_Field (Result, "tag")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Result, "tag"))
          /= Stabbypossum_JSON.Array_Value
      then
         return Result;
      end if;

      Tags := Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (Result, "tag"));
      for Index in 1 .. Length (Tags) loop
         declare
            Tag       : constant Stabbypossum_JSON.Value := Get (Tags, Index);
            Tag_Name  : constant String := Stabbypossum_JSON.String_Field (Tag, "name");
         begin
            if Stabbypossum_JSON.Kind (Tag) = Stabbypossum_JSON.Object_Value
              and then Stabbypossum_JSON.String_Field (Tag, "type") = "Emoji"
              and then Is_Remote_Emoji_Tag_Name (Tag_Name)
              and then Stabbypossum_JSON.Has_Field (Tag, "icon")
              and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Tag, "icon"))
                = Stabbypossum_JSON.Object_Value
            then
               declare
                  Remote_URL : constant String :=
                    Stabbypossum_JSON.String_Field
                      (Stabbypossum_JSON.Field (Tag, "icon"), "url");
               begin
                  if Remote_URL /= ""
                    and then not Stabbypossum_String_Helpers.Starts_With
                      (Remote_URL, To_String (Config.Baseurl))
                  then
                     if Picked >= Max_Remote_Emoji_Tags_Per_Object then
                        Stabbypossum_Log.Debug_XULF
                          (Context => "remote_emoji.import",
                           Event   => "tag-limit-reached",
                           Reason  => "max-emoji-tags-per-object",
                           File    =>
                             "src/activitypub/stabbypossum_remote_emoji_content.adb",
                           Line    => 323,
                           Site    => "xulf-7a2e9c4d-3f81-4b6a-9d2e-5c8f1a6b3e07",
                           Extra   =>
                             Stabbypossum_Log.Field
                               ("action", "import-remote-emoji-tags")
                             & Stabbypossum_Log.Field ("emoji-name", Tag_Name)
                             & Stabbypossum_Log.Field ("remote-url", Remote_URL)
                             & Stabbypossum_Log.Field
                               ("limit", Max_Remote_Emoji_Tags_Per_Object)
                             & Stabbypossum_Log.Field ("retry", "false"),
                           Required_Fields =>
                             "action,emoji-name,remote-url,limit,retry");
                     else
                        Picked := Picked + 1;
                        Slots (Picked) :=
                          (Tag_Index  => Index,
                           Tag_Name   => To_Unbounded_String (Tag_Name),
                           Remote_URL => To_Unbounded_String (Remote_URL),
                           Result     => <>);
                     end if;
                  end if;
               end;
            end if;
         end;
      end loop;

      if Picked = 0 then
         return Result;
      end if;

      Stabbypossum_Fetch_Pool.Run_All (Picked, Fetch'Access);

      declare
         Next : Positive := 1;
      begin
         for Index in 1 .. Length (Tags) loop
            declare
               Tag : Stabbypossum_JSON.Value := Get (Tags, Index);
            begin
               if Next <= Picked and then Slots (Next).Tag_Index = Index then
                  declare
                     Local_URL : constant String :=
                       Store_Remote_Emoji
                         (Config,
                          To_String (Slots (Next).Tag_Name),
                          To_String (Slots (Next).Remote_URL),
                          Slots (Next).Result);
                     Icon : Stabbypossum_JSON.Value :=
                       Stabbypossum_JSON.Field (Tag, "icon");
                  begin
                     if Local_URL /= "" then
                        Stabbypossum_JSON.Set_Field (Icon, "url", Local_URL);
                        Stabbypossum_JSON.Set_Field (Icon, "mediaType", Media_Type (Local_URL));
                        Stabbypossum_JSON.Set_Field (Tag, "id", Local_URL);
                        Stabbypossum_JSON.Set_Field (Tag, "icon", Icon);
                        Changed := True;
                     end if;
                  end;
                  Next := Next + 1;
               end if;
               Append (New_Tags, Tag);
            end;
         end loop;
      end;

      if Changed then
         Stabbypossum_JSON.Set_Field (Result, "tag", New_Tags);
      end if;

      return Result;
   end Import_Remote_Emoji_Tags;

end Stabbypossum_Remote_Emoji_Content;
