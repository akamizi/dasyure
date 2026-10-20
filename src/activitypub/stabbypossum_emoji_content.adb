with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Stabbypossum_Content_Type_Helpers;
with Stabbypossum_Escaping_Helpers;
with Stabbypossum_Emoji_Helpers;
with Stabbypossum_FS;
with Stabbypossum_Log;
with Stabbypossum_Remote_Emoji_Content;
with Stabbypossum_URL_Helpers;

package body Stabbypossum_Emoji_Content is
   use type Stabbypossum_JSON.Value_Kind;
   use Ada.Strings.Unbounded;
   use Stabbypossum_JSON;
   use type Ada.Calendar.Time;

   function Media_Type (URL : String) return String is
   begin
      return Stabbypossum_Content_Type_Helpers.Attachment_Media_Type (URL);
   end Media_Type;

   Bundled_Emoji_Map_Root : constant String :=
     Ada.Directories.Compose
       (Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Current_Directory, "static"),
           "stabbypossum"),
        "emoji-packs");
   protected Bundled_Cache is
      procedure Begin_Load (Should_Load : out Boolean);
      procedure Publish (New_Data : Stabbypossum_JSON.Value; New_Count : Natural);
      function Snapshot return Stabbypossum_JSON.Value;
      function Entry_Count return Natural;
      function Is_Loading return Boolean;
      function Is_Ready return Boolean;
   private
      Loading : Boolean := False;
      Ready   : Boolean := False;
      Data    : Stabbypossum_JSON.Value := Create_Object;
      Count   : Natural := 0;
   end Bundled_Cache;

   protected body Bundled_Cache is
      procedure Begin_Load (Should_Load : out Boolean) is
      begin
         Should_Load := not Loading and then not Ready;
         if Should_Load then
            Loading := True;
         end if;
      end Begin_Load;

      procedure Publish (New_Data : Stabbypossum_JSON.Value; New_Count : Natural) is
      begin
         Data := New_Data;
         Count := New_Count;
         Loading := False;
         Ready := True;
      end Publish;

      function Snapshot return Stabbypossum_JSON.Value is
      begin
         return Data;
      end Snapshot;

      function Entry_Count return Natural is
      begin
         return Count;
      end Entry_Count;

      function Is_Loading return Boolean is
      begin
         return Loading;
      end Is_Loading;

      function Is_Ready return Boolean is
      begin
         return Ready;
      end Is_Ready;
   end Bundled_Cache;

   function Resolve_Emoji_URL
     (Config : Stabbypossum_Server_Config.Server_Config;
      Value  : String) return String
   is
      Target : constant String := To_String (Config.Baseurl);
   begin
      if not Stabbypossum_URL_Helpers.Site_Relative_Resolution_Input_Accepted
        (Target, Value)
      then
         Stabbypossum_Log.Debug_XULF
           (Context => "emoji.url",
            Event   => "resolution-skipped",
            Reason  => "url-input-exceeds-resolution-contract",
            File    => "src/activitypub/stabbypossum_emoji_content.adb",
            Line    => 40,
            Site    => "xulf-183f90c5-688f-4416-b88d-250bc30e1af1",
            Extra   =>
              Stabbypossum_Log.Field ("action", "resolve-site-relative-url")
              & Stabbypossum_Log.Field ("target", Target)
              & Stabbypossum_Log.Field ("target-length", Target'Length)
              & Stabbypossum_Log.Field ("value", Value)
              & Stabbypossum_Log.Field ("value-length", Value'Length)
              & Stabbypossum_Log.Field ("resolved", "false")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,target,target-length,value,value-length,resolved,retry");
         return Value;
      end if;

      return Stabbypossum_URL_Helpers.Resolve_Site_Relative_URL
        (Target, Value);
   end Resolve_Emoji_URL;

   function JSON_Object_Field_Count (Data : Stabbypossum_JSON.Value) return Natural
     renames Stabbypossum_JSON.Field_Count;

   procedure Initialize_Bundled_Emoji_Catalog is
      package String_Vectors is new Ada.Containers.Indefinite_Vectors
        (Positive, String);
      package String_Sorting is new String_Vectors.Generic_Sorting;

      Pack_Directories : String_Vectors.Vector;
      Catalog : Stabbypossum_JSON.Value := Create_Object;
      Packs_Loaded : Natural := 0;
      Total_Accepted : Natural := 0;
      Total_Rejected : Natural := 0;
      Should_Load : Boolean := False;
      Started : constant Ada.Calendar.Time := Ada.Calendar.Clock;

      procedure Remember_Pack_Directory (Path : String) is
      begin
         Pack_Directories.Append (Path);
      end Remember_Pack_Directory;

      procedure Load_Pack (Directory : String) is
         Path : constant String :=
           Ada.Directories.Compose (Directory, "emojis.snippet.json");
         Accepted : Natural := 0;
         Rejected : Natural := 0;

         procedure Merge_Field (Name : String; Value : Stabbypossum_JSON.Value) is
            Value_Is_String : constant Boolean :=
              Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value;
            Shortcode_Valid : constant Boolean :=
              Stabbypossum_Emoji_Helpers.Bundled_Shortcode_Accepted (Name);
            Already_Present : constant Boolean := Stabbypossum_JSON.Has_Field (Catalog, Name);
            Should_Store : constant Boolean :=
              Value_Is_String
              and then Shortcode_Valid
              and then Stabbypossum_Emoji_Helpers
                .Catalog_Entry_Should_Be_Stored
                  (Already_Present => Already_Present,
                   May_Overwrite   => False);
         begin
            if Should_Store then
               Stabbypossum_JSON.Set_Field (Catalog, Name, String'(Stabbypossum_JSON.Get (Value)));
               Accepted := Accepted + 1;
            else
               Rejected := Rejected + 1;
               Stabbypossum_Log.Debug_XULF
                 (Context => "emoji.catalog.startup",
                  Event   => "entry-rejected",
                  Reason  =>
                    (if not Value_Is_String then "value-is-not-a-string"
                     elsif not Shortcode_Valid
                     then "shortcode-violates-collection-name-contract"
                     else "shortcode-already-imported"),
                  File    => "src/activitypub/stabbypossum_emoji_content.adb",
                  Line    => 179,
                  Site    => "xulf-d1e5a032-9db2-46cb-858c-a31170a44d9e",
                  Extra   =>
                    Stabbypossum_Log.Field
                      ("action", "import-bundled-emoji-entry")
                    & Stabbypossum_Log.Field
                      ("pack", Ada.Directories.Simple_Name (Directory))
                    & Stabbypossum_Log.Field ("path", Path)
                    & Stabbypossum_Log.Field ("shortcode", Name)
                    & Stabbypossum_Log.Field
                      ("value-kind", Stabbypossum_JSON.Value_Kind'Image (Stabbypossum_JSON.Kind (Value)))
                    & Stabbypossum_Log.Field
                      ("shortcode-valid",
                       (if Shortcode_Valid then "true" else "false"))
                    & Stabbypossum_Log.Field
                      ("already-present",
                       (if Already_Present then "true" else "false"))
                    & Stabbypossum_Log.Field ("accepted", "false")
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,pack,path,shortcode,value-kind,shortcode-valid,"
                    & "already-present,accepted,retry");
            end if;
         end Merge_Field;
      begin
         if not Stabbypossum_FS.Exists_Under (Bundled_Emoji_Map_Root, Path) then
            Stabbypossum_Log.Debug_XULF
              (Context => "emoji.catalog.startup",
               Event   => "pack-skipped",
               Reason  => "snippet-file-missing",
               File    => "src/activitypub/stabbypossum_emoji_content.adb",
               Line    => 105,
               Site    => "xulf-6c6abca6-14e8-46b6-9d0c-59e634472efa",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "load-bundled-emoji-pack")
                 & Stabbypossum_Log.Field
                   ("pack", Ada.Directories.Simple_Name (Directory))
                 & Stabbypossum_Log.Field ("path", Path)
                 & Stabbypossum_Log.Field ("exists", "false")
                 & Stabbypossum_Log.Field ("accepted", 0)
                 & Stabbypossum_Log.Field ("rejected", 0)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,pack,path,exists,accepted,rejected,retry");
            return;
         end if;

         declare
            Data : constant Stabbypossum_JSON.Value :=
              Read
                (Stabbypossum_FS.Read_Text_File_Under
                   (Bundled_Emoji_Map_Root, Path));
         begin
            if Stabbypossum_JSON.Kind (Data) = Stabbypossum_JSON.Object_Value then
               Stabbypossum_JSON.Iterate (Data, Merge_Field'Access);
            else
               Rejected := Rejected + 1;
            end if;
         end;
         Packs_Loaded := Packs_Loaded + 1;
         Total_Accepted := Total_Accepted + Accepted;
         Total_Rejected := Total_Rejected + Rejected;
         Stabbypossum_Log.Debug_XULF
           (Context => "emoji.catalog.startup",
            Event   => "pack-loaded",
            Reason  => "snippet-merged",
            File    => "src/activitypub/stabbypossum_emoji_content.adb",
            Line    => 145,
            Site    => "xulf-900c950d-eebf-45ef-a9df-e88f9071c81d",
            Extra   =>
              Stabbypossum_Log.Field ("action", "load-bundled-emoji-pack")
              & Stabbypossum_Log.Field
                ("pack", Ada.Directories.Simple_Name (Directory))
              & Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("exists", "true")
              & Stabbypossum_Log.Field ("accepted", Accepted)
              & Stabbypossum_Log.Field ("rejected", Rejected)
              & Stabbypossum_Log.Field
                ("catalog-count", JSON_Object_Field_Count (Catalog))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,pack,path,exists,accepted,rejected,catalog-count,retry");
      exception
         when Error : others =>
            Total_Accepted := Total_Accepted + Accepted;
            Total_Rejected := Total_Rejected + Rejected + 1;
            Stabbypossum_Log.Error_XULF
              (Context => "emoji.catalog.startup",
               Event   => "pack-load-failed",
               Reason  => "bundled-emoji-pack-read-exception",
               File    => "src/activitypub/stabbypossum_emoji_content.adb",
               Line    => 174,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "load-bundled-emoji-pack")
                 & Stabbypossum_Log.Field
                   ("pack", Ada.Directories.Simple_Name (Directory))
                 & Stabbypossum_Log.Field ("path", Path)
                 & Stabbypossum_Log.Field ("accepted", Accepted)
                 & Stabbypossum_Log.Field ("rejected", Rejected)
                 & Stabbypossum_Log.Field
                   ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Stabbypossum_Log.Field ("retry", "false"));
      end Load_Pack;
   begin
      Bundled_Cache.Begin_Load (Should_Load);
      if not Should_Load then
         return;
      end if;

      Stabbypossum_FS.Map_Immediate_Subdirectories_Under
        (Bundled_Emoji_Map_Root, Remember_Pack_Directory'Access);
      String_Sorting.Sort (Pack_Directories);
      for Directory of Pack_Directories loop
         Load_Pack (Directory);
      end loop;

      Bundled_Cache.Publish (Catalog, JSON_Object_Field_Count (Catalog));
      Stabbypossum_Log.Debug_XULF
        (Context => "emoji.catalog.startup",
         Event   => "catalog-initialized",
         Reason  => "all-discovered-packs-processed",
         File    => "src/activitypub/stabbypossum_emoji_content.adb",
         Line    => 207,
         Site    => "xulf-722ab3b7-30aa-4f38-9531-cd326251930d",
         Extra   =>
           Stabbypossum_Log.Field ("action", "initialize-bundled-emoji-catalog")
           & Stabbypossum_Log.Field ("root", Bundled_Emoji_Map_Root)
           & Stabbypossum_Log.Field
             ("packs-discovered", Integer (Pack_Directories.Length))
           & Stabbypossum_Log.Field ("packs-loaded", Packs_Loaded)
           & Stabbypossum_Log.Field ("accepted", Total_Accepted)
           & Stabbypossum_Log.Field ("rejected", Total_Rejected)
           & Stabbypossum_Log.Field
             ("catalog-count", JSON_Object_Field_Count (Catalog))
           & Stabbypossum_Log.Field ("image-bytes-loaded", 0)
           & Stabbypossum_Log.Field
             ("duration-ms",
              Integer ((Ada.Calendar.Clock - Started) * 1_000.0))
           & Stabbypossum_Log.Field ("state", "ready")
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,root,packs-discovered,packs-loaded,accepted,rejected,"
           & "catalog-count,image-bytes-loaded,duration-ms,state,retry");
   exception
      when Error : others =>
         Bundled_Cache.Publish (Catalog, JSON_Object_Field_Count (Catalog));
         Stabbypossum_Log.Error_XULF
           (Context => "emoji.catalog.startup",
            Event   => "catalog-initialization-failed",
            Reason  => "bundled-emoji-discovery-exception",
            File    => "src/activitypub/stabbypossum_emoji_content.adb",
            Line    => 236,
            Extra   =>
              Stabbypossum_Log.Field
                ("action", "initialize-bundled-emoji-catalog")
              & Stabbypossum_Log.Field ("root", Bundled_Emoji_Map_Root)
              & Stabbypossum_Log.Field
                ("packs-discovered", Integer (Pack_Directories.Length))
              & Stabbypossum_Log.Field ("packs-loaded", Packs_Loaded)
              & Stabbypossum_Log.Field ("accepted", Total_Accepted)
              & Stabbypossum_Log.Field ("rejected", Total_Rejected)
              & Stabbypossum_Log.Field
                ("duration-ms",
                 Integer ((Ada.Calendar.Clock - Started) * 1_000.0))
              & Stabbypossum_Log.Field ("state", "ready-partial")
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "false"));
   end Initialize_Bundled_Emoji_Catalog;

   task type Bundled_Catalog_Loader;

   task body Bundled_Catalog_Loader is
   begin
      Initialize_Bundled_Emoji_Catalog;
   end Bundled_Catalog_Loader;

   type Bundled_Catalog_Loader_Access is access all Bundled_Catalog_Loader;
   Background_Loader : Bundled_Catalog_Loader_Access := null;

   procedure Start_Bundled_Emoji_Catalog_Load is
   begin
      if Background_Loader = null then
         Stabbypossum_Log.Debug_XULF
           (Context => "emoji.catalog.startup",
            Event   => "background-load-started",
            Reason  => "server-startup",
            File    => "src/activitypub/stabbypossum_emoji_content.adb",
            Line    => 329,
            Site    => "xulf-47ea4f24-5b13-450b-bc73-451524eb8e17",
            Extra   =>
              Stabbypossum_Log.Field
                ("action", "start-bundled-emoji-catalog-loader")
              & Stabbypossum_Log.Field ("root", Bundled_Emoji_Map_Root)
              & Stabbypossum_Log.Field ("state", "loading")
              & Stabbypossum_Log.Field ("image-bytes-loaded", 0)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,root,state,image-bytes-loaded,retry");
         Background_Loader := new Bundled_Catalog_Loader;
         -- Do not let the first HTTP request win the scheduling race and
         -- perform the synchronous fallback itself. Wait only until the
         -- task has claimed the load; the expensive parsing remains fully
         -- asynchronous.
         for Attempt in 1 .. 1_000 loop
            exit when Bundled_Cache.Is_Loading or else Bundled_Cache.Is_Ready;
            delay 0.001;
         end loop;
      end if;
   end Start_Bundled_Emoji_Catalog_Load;

   function Emoji_Map
     (Config : Stabbypossum_Server_Config.Server_Config) return Stabbypossum_JSON.Value
   is
      Runtime_Root : constant String :=
        Ada.Directories.Full_Name (To_String (Config.Basedir));
      Runtime_Path : constant String :=
        Ada.Directories.Compose (Runtime_Root, "emojis.json");
      Result : Stabbypossum_JSON.Value := Create_Object;

      procedure Put
        (Name      : String;
         Value     : Stabbypossum_JSON.Value;
         Overwrite : Boolean;
         Accepted  : in out Natural;
         Rejected  : in out Natural)
      is
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value
           and then Stabbypossum_Emoji_Helpers.Catalog_Entry_Should_Be_Stored
             (Already_Present => Stabbypossum_JSON.Has_Field (Result, Name),
              May_Overwrite   => Overwrite)
         then
            Stabbypossum_JSON.Set_Field (Result, Name,
               Resolve_Emoji_URL (Config, String'(Stabbypossum_JSON.Get (Value))));
            Accepted := Accepted + 1;
         else
            Rejected := Rejected + 1;
         end if;
      end Put;

      procedure Merge_Map
        (Data      : Stabbypossum_JSON.Value;
         Overwrite : Boolean;
         Accepted  : out Natural;
         Rejected  : out Natural)
      is
         procedure Merge_Field (Name : String; Value : Stabbypossum_JSON.Value) is
            procedure Merge_Category
              (Child_Name : String;
               Child      : Stabbypossum_JSON.Value) is
            begin
               Put
                 (Child_Name, Child, Overwrite, Accepted, Rejected);
            end Merge_Category;
         begin
            if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.String_Value then
               Put (Name, Value, Overwrite, Accepted, Rejected);
            elsif Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value then
               -- Runtime emojis.json historically permits one category
               -- level.  Flatten it here so every consumer sees the same
               -- shortcode -> URL/text shape.
               Stabbypossum_JSON.Iterate (Value, Merge_Category'Access);
            else
               Rejected := Rejected + 1;
            end if;
         end Merge_Field;
      begin
         Accepted := 0;
         Rejected := 0;
         if Stabbypossum_JSON.Kind (Data) = Stabbypossum_JSON.Object_Value then
            Stabbypossum_JSON.Iterate (Data, Merge_Field'Access);
         else
            Rejected := Rejected + 1;
         end if;
      end Merge_Map;

      procedure Merge_File
        (Root      : String;
         Path      : String;
         Source    : String;
         Overwrite : Boolean)
      is
         Accepted : Natural := 0;
         Rejected : Natural := 0;
      begin
         if not Stabbypossum_FS.Exists_Under (Root, Path) then
            Stabbypossum_Log.Debug_XULF
              (Context => "emoji.catalog",
               Event   => "source-skipped",
               Reason  => "source-file-missing",
               File    => "src/activitypub/stabbypossum_emoji_content.adb",
               Line    => 105,
               Site    => "xulf-92d8f1b4-2f65-45c8-a9b3-64e2f17a5d0c",
               Extra   =>
                 Stabbypossum_Log.Field ("action", "merge-emoji-catalog")
                 & Stabbypossum_Log.Field ("source", Source)
                 & Stabbypossum_Log.Field ("path", Path)
                 & Stabbypossum_Log.Field ("exists", "false")
                 & Stabbypossum_Log.Field
                   ("overwrite", Boolean'Image (Overwrite))
                 & Stabbypossum_Log.Field ("accepted", 0)
                 & Stabbypossum_Log.Field ("rejected", 0)
                 & Stabbypossum_Log.Field
                   ("catalog-count", JSON_Object_Field_Count (Result))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,source,path,exists,overwrite,accepted,rejected,"
                 & "catalog-count,retry");
            return;
         end if;

         Merge_Map
           (Read (Stabbypossum_FS.Read_Text_File_Under (Root, Path)),
            Overwrite,
            Accepted,
            Rejected);
         Stabbypossum_Log.Debug_XULF
           (Context => "emoji.catalog",
            Event   => "source-merged",
            Reason  => "normal-flow",
            File    => "src/activitypub/stabbypossum_emoji_content.adb",
            Line    => 132,
            Site    => "xulf-5a1c9e37-8d42-4b76-b0f5-3e91a6d2c847",
            Extra   =>
              Stabbypossum_Log.Field ("action", "merge-emoji-catalog")
              & Stabbypossum_Log.Field ("source", Source)
              & Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("exists", "true")
              & Stabbypossum_Log.Field
                ("overwrite", Boolean'Image (Overwrite))
              & Stabbypossum_Log.Field ("accepted", Accepted)
              & Stabbypossum_Log.Field ("rejected", Rejected)
              & Stabbypossum_Log.Field
                ("catalog-count", JSON_Object_Field_Count (Result))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,source,path,exists,overwrite,accepted,rejected,"
              & "catalog-count,retry");
      exception
         when Error : others =>
            Stabbypossum_Log.Error_XULF
              (Context => "emoji.catalog",
               Event   => "catalog-read-failed",
               Reason  => "emoji-catalog-read-exception",
               File    => "src/activitypub/stabbypossum_emoji_content.adb",
               Line    => 102,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "merge-emoji-catalog")
                 & Stabbypossum_Log.Field ("source", Source)
                 & Stabbypossum_Log.Field ("path", Path)
                 & Stabbypossum_Log.Field
                   ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Stabbypossum_Log.Field ("accepted", Accepted)
                 & Stabbypossum_Log.Field ("rejected", Rejected)
                 & Stabbypossum_Log.Field
                   ("catalog-count", JSON_Object_Field_Count (Result))
                 & Stabbypossum_Log.Field ("retry", "false"));
      end Merge_File;

      Remote : Stabbypossum_JSON.Value;
      Bundled_Accepted : Natural := 0;
      Remote_Accepted : Natural := 0;
      Remote_Rejected : Natural := 0;
      procedure Merge_Remote (Name : String; Value : Stabbypossum_JSON.Value) is
      begin
         if Stabbypossum_JSON.Kind (Value) = Stabbypossum_JSON.Object_Value
           and then Stabbypossum_JSON.Has_Field (Value, "url")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Value, "url"))
             = Stabbypossum_JSON.String_Value
         then
            Put
              (Name,
               Stabbypossum_JSON.Field (Value, "url"),
               Overwrite => False,
               Accepted  => Remote_Accepted,
               Rejected  => Remote_Rejected);
         else
            Remote_Rejected := Remote_Rejected + 1;
         end if;
      end Merge_Remote;
   begin
      -- The server initializes this before accepting requests. Single-shot
      -- CLI commands use this idempotent fallback.
      Initialize_Bundled_Emoji_Catalog;
      Result := Bundled_Cache.Snapshot;
      Bundled_Accepted := JSON_Object_Field_Count (Result);
      Stabbypossum_Log.Debug_XULF
        (Context => "emoji.catalog",
         Event   => "source-merged",
         Reason  =>
           (if Bundled_Cache.Is_Ready
            then "startup-cache-merged"
            else "startup-cache-loading"),
         File    => "src/activitypub/stabbypossum_emoji_content.adb",
         Line    => 383,
         Site    => "xulf-204c48d1-acf7-458f-98d3-71683124e7e4",
         Extra   =>
           Stabbypossum_Log.Field ("action", "merge-emoji-catalog")
           & Stabbypossum_Log.Field ("source", "bundled-startup-cache")
           & Stabbypossum_Log.Field ("path", Bundled_Emoji_Map_Root)
           & Stabbypossum_Log.Field
             ("exists", Boolean'Image (Bundled_Cache.Is_Ready))
           & Stabbypossum_Log.Field
             ("state",
              (if Bundled_Cache.Is_Ready then "ready" else "loading"))
           & Stabbypossum_Log.Field ("overwrite", "true")
           & Stabbypossum_Log.Field ("accepted", Bundled_Accepted)
           & Stabbypossum_Log.Field ("rejected", 0)
           & Stabbypossum_Log.Field
             ("catalog-count", JSON_Object_Field_Count (Result))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,source,path,exists,state,overwrite,accepted,rejected,"
           & "catalog-count,retry");

      -- Instance configuration wins over the bundled defaults.
      Merge_File
        (Runtime_Root,
         Runtime_Path,
         "runtime",
         Overwrite => True);

      -- Federated/cache entries fill the remaining names.  A remote actor
      -- must never replace an administrator-selected local emoji that uses
      -- the same shortcode.
      Remote := Stabbypossum_Remote_Emoji_Content.Remote_Emoji_Map (Config);
      if Stabbypossum_JSON.Kind (Remote) = Stabbypossum_JSON.Object_Value then
         Stabbypossum_JSON.Iterate (Remote, Merge_Remote'Access);
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "emoji.catalog",
         Event   => "catalog-ready",
         Reason  => "normal-flow",
         File    => "src/activitypub/stabbypossum_emoji_content.adb",
         Line    => 202,
         Site    => "xulf-c7e4a290-1d63-4f58-9b42-6a0e35d817fc",
         Extra   =>
           Stabbypossum_Log.Field ("action", "build-emoji-catalog")
           & Stabbypossum_Log.Field
             ("remote-registry-count", JSON_Object_Field_Count (Remote))
           & Stabbypossum_Log.Field ("remote-accepted", Remote_Accepted)
           & Stabbypossum_Log.Field ("remote-rejected", Remote_Rejected)
           & Stabbypossum_Log.Field
             ("catalog-count", JSON_Object_Field_Count (Result))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,remote-registry-count,remote-accepted,remote-rejected,"
           & "catalog-count,retry");

      return Result;
   end Emoji_Map;

   function Emoji_Map_Value
     (Config : Stabbypossum_Server_Config.Server_Config;
      Name   : String) return String
   is
      Runtime_Root : constant String :=
        Ada.Directories.Full_Name (To_String (Config.Basedir));
      Runtime_Path : constant String :=
        Ada.Directories.Compose (Runtime_Root, "emojis.json");
      Runtime : Stabbypossum_JSON.Value := Create_Object;
      Remote : Stabbypossum_JSON.Value := Create_Object;
      Bundled : Stabbypossum_JSON.Value := Create_Object;
      Found : Unbounded_String;
      Source : Unbounded_String;

      function Value_From_Map
        (Data : Stabbypossum_JSON.Value;
         Key  : String) return String
      is
         Result : Unbounded_String;
         procedure Search_Category
           (Category_Name : String;
            Category      : Stabbypossum_JSON.Value)
         is
            pragma Unreferenced (Category_Name);
         begin
            if Length (Result) = 0
              and then Stabbypossum_JSON.Kind (Category) = Stabbypossum_JSON.Object_Value
              and then Stabbypossum_JSON.Has_Field (Category, Key)
              and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Category, Key))
                = Stabbypossum_JSON.String_Value
            then
               Result := To_Unbounded_String (String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Category,
                 Key))));
            end if;
         end Search_Category;
      begin
         if Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value then
            return "";
         end if;
         if Stabbypossum_JSON.Has_Field (Data, Key)
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Data, Key))
             = Stabbypossum_JSON.String_Value
         then
            return String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Data, Key)));
         end if;
         Stabbypossum_JSON.Iterate (Data, Search_Category'Access);
         return To_String (Result);
      end Value_From_Map;

      procedure Load_Runtime is
      begin
         if Stabbypossum_FS.Exists_Under (Runtime_Root, Runtime_Path) then
            Runtime :=
              Read
                (Stabbypossum_FS.Read_Text_File_Under
                   (Runtime_Root, Runtime_Path));
         end if;
      exception
         when Error : others =>
            Stabbypossum_Log.Error_XULF
              (Context => "emoji.catalog",
               Event   => "lookup-source-failed",
               Reason  => "runtime-emoji-map-read-exception",
               File    => "src/activitypub/stabbypossum_emoji_content.adb",
               Line    => 555,
               Extra   =>
                 Stabbypossum_Log.Field ("action", "lookup-emoji")
                 & Stabbypossum_Log.Field ("source", "runtime")
                 & Stabbypossum_Log.Field ("path", Runtime_Path)
                 & Stabbypossum_Log.Field ("shortcode", Name)
                 & Stabbypossum_Log.Field
                   ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Stabbypossum_Log.Field ("retry", "false"));
            Runtime := Create_Object;
      end Load_Runtime;
   begin
      Initialize_Bundled_Emoji_Catalog;
      Bundled := Bundled_Cache.Snapshot;
      Load_Runtime;
      Found := To_Unbounded_String (Value_From_Map (Runtime, Name));
      if Length (Found) > 0 then
         Source := To_Unbounded_String ("runtime");
      elsif Stabbypossum_JSON.Kind (Bundled) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Has_Field (Bundled, Name)
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Bundled, Name))
          = Stabbypossum_JSON.String_Value
      then
         Found := To_Unbounded_String
           (String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Bundled, Name))));
         Source := To_Unbounded_String ("bundled-startup-cache");
      else
         Remote := Stabbypossum_Remote_Emoji_Content.Remote_Emoji_Map (Config);
         if Stabbypossum_JSON.Kind (Remote) = Stabbypossum_JSON.Object_Value
           and then Stabbypossum_JSON.Has_Field (Remote, Name)
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Remote, Name))
             = Stabbypossum_JSON.Object_Value
           and then Stabbypossum_JSON.Get (Remote, Name).Has_Field ("url")
           and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Remote, Name),
             "url")) =
             Stabbypossum_JSON.String_Value
         then
            Found := To_Unbounded_String
              (String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Remote, Name),
                "url"))));
            Source := To_Unbounded_String ("federated-cache");
         end if;
      end if;

      if Length (Found) > 0 then
         declare
            Resolved : constant String :=
              Resolve_Emoji_URL (Config, To_String (Found));
         begin
         Stabbypossum_Log.Debug_XULF
           (Context => "emoji.catalog",
            Event   => "lookup-hit",
            Reason  => "shortcode-resolved",
            File    => "src/activitypub/stabbypossum_emoji_content.adb",
            Line    => 239,
            Site    => "xulf-3b5f7a81-d2e4-46c9-8f10-a6d37e52b904",
            Extra   =>
              Stabbypossum_Log.Field ("action", "lookup-emoji")
              & Stabbypossum_Log.Field ("source", To_String (Source))
              & Stabbypossum_Log.Field ("shortcode", Name)
              & Stabbypossum_Log.Field ("resolved-url", Resolved)
              & Stabbypossum_Log.Field
                ("bundled-count", Bundled_Cache.Entry_Count)
              & Stabbypossum_Log.Field
                ("runtime-count", JSON_Object_Field_Count (Runtime))
              & Stabbypossum_Log.Field
                ("remote-count", JSON_Object_Field_Count (Remote))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,source,shortcode,resolved-url,bundled-count,"
              & "runtime-count,remote-count,retry");
            return Resolved;
         end;
      end if;

      Stabbypossum_Log.Debug_XULF
        (Context => "emoji.catalog",
         Event   => "lookup-miss",
         Reason  => "shortcode-not-found",
         File    => "src/activitypub/stabbypossum_emoji_content.adb",
         Line    => 258,
         Site    => "xulf-e861d4c2-7a39-45b0-93f6-1c28a5d74e0b",
         Extra   =>
           Stabbypossum_Log.Field ("action", "lookup-emoji")
           & Stabbypossum_Log.Field ("source", "none")
           & Stabbypossum_Log.Field ("shortcode", Name)
           & Stabbypossum_Log.Field ("resolved-url", "n/a")
           & Stabbypossum_Log.Field
             ("bundled-count", Bundled_Cache.Entry_Count)
           & Stabbypossum_Log.Field
             ("runtime-count", JSON_Object_Field_Count (Runtime))
           & Stabbypossum_Log.Field
             ("remote-count", JSON_Object_Field_Count (Remote))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,source,shortcode,resolved-url,bundled-count,"
           & "runtime-count,remote-count,retry");
      return "";
   end Emoji_Map_Value;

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

   function Replace_All
     (Value : String;
      From  : String;
      To    : String) return String
   is
      Result : Unbounded_String;
      Pos    : Positive := Value'First;
   begin
      if Value = "" or else From = "" then
         return Value;
      end if;

      while Pos <= Value'Last loop
         declare
            Hit : constant Natural :=
              Ada.Strings.Fixed.Index (Value (Pos .. Value'Last), From);
         begin
            if Hit = 0 then
               Append (Result, Value (Pos .. Value'Last));
               exit;
            end if;

            if Hit > Pos then
               Append (Result, Value (Pos .. Hit - 1));
            end if;

            Append (Result, To);
            Pos := Hit + From'Length;
         end;
      end loop;

      return To_String (Result);
   end Replace_All;

   function Tags_Already_Has_Name
     (Tags : in out Stabbypossum_JSON.Value;
      Name : String) return Boolean
   is
      Existing : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Tags);
   begin
      for Index in 1 .. Length (Existing) loop
         declare
            Item : constant Stabbypossum_JSON.Value := Get (Existing, Index);
         begin
            if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.Object_Value
              and then Stabbypossum_JSON.Has_Field (Item, "name")
              and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Item, "name"))
                = Stabbypossum_JSON.String_Value
              and then String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (Item, "name"))) = Name
            then
               return True;
            end if;
         end;
      end loop;

      return False;
   end Tags_Already_Has_Name;

   procedure Add_Emoji_Tag
     (Tags : in out Stabbypossum_JSON.Value;
      Name : String;
      URL  : String)
   is
      Tag  : Stabbypossum_JSON.Value := Create_Object;
      Icon : Stabbypossum_JSON.Value := Create_Object;
      Mime : constant String := Media_Type (URL);
   begin
      -- Apply_Emojis can run more than once against the same Tags
      -- accumulator (e.g. once for a local actor's name, once for its
      -- bio): a shortcode used in both must still produce exactly one
      -- Emoji tag, not one per call that happened to find it.
      if Tags_Already_Has_Name (Tags, Name) then
         return;
      end if;

      Stabbypossum_JSON.Set_Field (Tag, "id", URL);
      Tag := Stabbypossum_JSON.With_Field (Tag, "type", Stabbypossum_JSON.Create ("Emoji"));
      Stabbypossum_JSON.Set_Field (Tag, "name", Name);
      Stabbypossum_JSON.Set_Field (Tag, "updated", ISO_UTC_Now);
      Icon := Stabbypossum_JSON.With_Field (Icon, "type", Stabbypossum_JSON.Create ("Image"));
      Stabbypossum_JSON.Set_Field (Icon, "mediaType", Mime);
      Stabbypossum_JSON.Set_Field (Icon, "url", URL);
      Stabbypossum_JSON.Set_Field (Tag, "icon", Icon);
      Append (Tags, Tag);
   end Add_Emoji_Tag;

   function Apply_Emojis
     (Config : Stabbypossum_Server_Config.Server_Config;
      Value  : String;
      Tags   : in out Stabbypossum_JSON.Value) return String
   is
      Path : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "emojis.json");
      Result : Unbounded_String := To_Unbounded_String (Value);
      Tags_Before : constant Natural := Length (Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Tags)));
      Candidates : Natural := 0;
      Matches : Natural := 0;
      Text_Replacements : Natural := 0;
   begin
      if Value = "" then
         Stabbypossum_Log.Debug_XULF
           (Context => "emoji.apply",
            Event   => "skipped",
            Reason  => "empty-value",
            File    => "src/activitypub/stabbypossum_emoji_content.adb",
            Line    => 179,
            Site    => "xulf-3d6a8f21-9c47-4e02-b5f1-2a8c6d4e7f39",
            Extra   =>
              Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("value-length", Value'Length)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "path,value-length,retry");
         return Value;
      end if;

      declare
         Cursor : Positive := Value'First;
      begin
         while Cursor <= Value'Last loop
            declare
               Open_Pos : constant Natural :=
                 Ada.Strings.Fixed.Index (Value (Cursor .. Value'Last), ":");
            begin
               exit when Open_Pos = 0 or else Open_Pos = Value'Last;
               declare
                  Close_Pos : constant Natural :=
                    Ada.Strings.Fixed.Index
                      (Value (Open_Pos + 1 .. Value'Last), ":");
               begin
                  exit when Close_Pos = 0;
                  declare
                     Name : constant String := Value (Open_Pos .. Close_Pos);
                  begin
                     if Stabbypossum_Emoji_Helpers.Shortcode_Accepted (Name) then
                        Candidates := Candidates + 1;
                        declare
                           Replacement : constant String :=
                             Emoji_Map_Value (Config, Name);
                        begin
                           if Replacement /= "" then
                              Matches := Matches + 1;
                              declare
                                 Mime : constant String :=
                                   Media_Type (Replacement);
                              begin
                                 if Stabbypossum_Emoji_Helpers.Picker_URL_Accepted
                                   (Replacement, Mime)
                                 then
                                    Add_Emoji_Tag
                                      (Tags, Name, Replacement);
                                 else
                                    Result :=
                                      To_Unbounded_String
                                        (Replace_All
                                           (To_String (Result),
                                            Name,
                                            Stabbypossum_Escaping_Helpers
                                              .Escape_Emoji_Replacement_Text
                                                (Replacement)));
                                    Text_Replacements :=
                                      Text_Replacements + 1;
                                 end if;
                              end;
                           end if;
                        end;
                        Cursor := Close_Pos + 1;
                     else
                        -- The second colon may itself open a valid shortcode
                        -- (for example after "https://"); advance only past
                        -- the rejected opener so it is reconsidered.
                        Cursor := Open_Pos + 1;
                     end if;
                  end;
               end;
            end;
         end loop;
      end;

      declare
         Tags_After : constant Natural := Length (Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Tags)));
      begin
         Stabbypossum_Log.Debug_XULF
           (Context => "emoji.apply",
            Event   => "applied",
            Reason  => "normal-flow",
            File    => "src/activitypub/stabbypossum_emoji_content.adb",
            Line    => 197,
            Site    => "xulf-6f92b4d8-1a3e-4c56-9d7f-8b2e5a1c4f60",
            Extra   =>
              Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("value-length", Value'Length)
              & Stabbypossum_Log.Field ("result-length", Length (Result))
              & Stabbypossum_Log.Field ("candidates", Candidates)
              & Stabbypossum_Log.Field ("matches", Matches)
              & Stabbypossum_Log.Field
                ("text-replacements", Text_Replacements)
              & Stabbypossum_Log.Field ("tags-added", Tags_After - Tags_Before)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "path,value-length,result-length,candidates,matches,"
              & "text-replacements,tags-added,retry");
      end;

      return To_String (Result);
   exception
      when E : others =>
         Stabbypossum_Log.Debug_XULF
           (Context => "emoji.apply",
            Event   => "apply-failed",
            Reason  => "emoji-map-apply-failed",
            File    => "src/activitypub/stabbypossum_emoji_content.adb",
            Line    => 227,
            Site    => "xulf-1b7e4c8a-9f3d-4a2c-8b1e-6d5f7a3c9e02",
            Extra   =>
              Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field
                ("error", Ada.Exceptions.Exception_Information (E))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "path,error,retry");
         return Value;
   end Apply_Emojis;

end Stabbypossum_Emoji_Content;
