with Ada.Directories;
with Ada.Exceptions;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Native_HTTP_Client;
with Stabbypossum_Byte_Strings;
with GNAT.MD5;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Feed_Helpers;
with Stabbypossum_Feed_Parser;
with Stabbypossum_FS;
with Stabbypossum_HTTP_Out_Helpers;
with Stabbypossum_Log;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_URL_Helpers;
with Stabbypossum_WordPress_Feed_Parser;

package body Stabbypossum_Feeds is
   use type Stabbypossum_JSON.Value_Kind;
   State_Schema : constant Positive := 1;
   Fetch_Timeout : constant Duration := 8.0;

   protected State_Gate is
      entry Lock;
      procedure Unlock;
   private
      Busy : Boolean := False;
   end State_Gate;

   protected body State_Gate is
      entry Lock when not Busy is
      begin
         Busy := True;
      end Lock;

      procedure Unlock is
      begin
         Busy := False;
      end Unlock;
   end State_Gate;

   function State_Path (User : Stabbypossum_Storage.User) return String is
     (Ada.Directories.Compose (To_String (User.Basedir), "feeds.json"));

   function Empty_State return Stabbypossum_JSON.Value is
      Result : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Result, "schema", State_Schema);
      Stabbypossum_JSON.Set_Field (Result, "feeds", Create_Array);
      return Result;
   end Empty_State;

   function Array_Field
     (Object : Stabbypossum_JSON.Value;
      Name   : String) return Stabbypossum_JSON.Value renames Stabbypossum_JSON.Array_Field;

   procedure Load_State
     (User    : Stabbypossum_Storage.User;
      State   : out Stabbypossum_JSON.Value;
      Success : out Boolean)
   is
      Root    : constant String := To_String (User.Basedir);
      Path    : constant String := State_Path (User);
      Raw     : Unbounded_String;
      Read_OK : Boolean := False;
   begin
      State := Empty_State;
      Success := False;
      if not Stabbypossum_FS.Exists_Under (Root, Path) then
         Success := True;
         return;
      end if;

      Stabbypossum_FS.Read_Exact_File_Under (Root, Path, Raw, Read_OK);
      if not Read_OK then
         return;
      end if;

      State := Read (To_String (Raw));
      Success := Stabbypossum_JSON.Kind (State) = Stabbypossum_JSON.Object_Value
        and then Stabbypossum_JSON.Natural_Field (State, "schema") = State_Schema
        and then Stabbypossum_JSON.Has_Field (State, "feeds")
        and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (State, "feeds"))
          = Stabbypossum_JSON.Array_Value;
   exception
      when others =>
         State := Empty_State;
         Success := False;
   end Load_State;

   function Save_State
     (User  : Stabbypossum_Storage.User;
      State : Stabbypossum_JSON.Value) return Boolean
   is
      Root : constant String := To_String (User.Basedir);
      Path : constant String := State_Path (User);
   begin
      return Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
        (Root, Path, Write (State), True);
   exception
      when others =>
         return False;
   end Save_State;

   function Feed_ID (URL : String) return String is
     (GNAT.MD5.Digest (URL));

   function Kind_Name
     (Kind : Stabbypossum_Feed_Helpers.Feed_Kind) return String
   is
   begin
      case Kind is
         when Stabbypossum_Feed_Helpers.RSS_2_0_Feed =>
            return "rss-2.0";
         when Stabbypossum_Feed_Helpers.Atom_Feed =>
            return "atom";
         when Stabbypossum_Feed_Helpers.WordPress_JSON_Feed =>
            return "wordpress-json";
         when Stabbypossum_Feed_Helpers.Unsupported_Feed =>
            return "unsupported";
      end case;
   end Kind_Name;

   procedure Fetch_And_Parse
     (URL           : String;
      Etag          : String;
      Last_Modified : String;
      Response      : out Stabbypossum_S2S_HTTP.HTTP_Result;
      Parsed   : out Stabbypossum_Feed_Parser.Parsed_Feed;
      Success  : out Boolean;
      Error    : out Unbounded_String)
   is
      Called : Boolean := False;

      procedure Consume
        (Connection   : aliased in out Native_HTTP_Client.Stream;
         Content_Type : String)
      is
      begin
         if Stabbypossum_HTTP_Out_Helpers.Is_JSON_Content_Type (Content_Type) then
            declare
               use Ada.Streams;
               Buffer : Stream_Element_Array (1 .. 4_096);
               Last   : Stream_Element_Offset;
               Payload : Unbounded_String;
               Rejected : Boolean := False;
            begin
               loop
                  Native_HTTP_Client.Read_Some (Connection, Buffer, Last);
                  exit when Last < Buffer'First;
                  declare
                     Chunk : constant String :=
                       Stabbypossum_Byte_Strings.To_String
                         (Buffer (Buffer'First .. Last));
                  begin
                     if Chunk'Length >
                       Stabbypossum_HTTP_Out_Helpers.Max_JSON_Body_Length
                         - Length (Payload)
                     then
                        Rejected := True;
                        exit;
                     end if;
                     Append (Payload, Chunk);
                  end;
               end loop;

               if Rejected then
                  Success := False;
                  Error := To_Unbounded_String ("feed-size-rejected");
               else
                  Stabbypossum_WordPress_Feed_Parser.Parse
                    (To_String (Payload), Parsed, Success, Error);
               end if;
            end;
         else
            Stabbypossum_Feed_Parser.Parse_First
              (Connection, Parsed, Success, Error);
         end if;
      end Consume;
   begin
      Parsed := (others => <>);
      Success := False;
      Error := Null_Unbounded_String;
      Stabbypossum_S2S_HTTP.Plain_Stream_Feed
        (URL            => URL,
         Result         => Response,
         Process_Called => Called,
         Process        => Consume'Access,
         Etag           => Etag,
         Last_Modified  => Last_Modified,
         Timeout        => Fetch_Timeout);
      if Response.Status in 200 .. 299 and then not Called then
         Error := To_Unbounded_String ("feed-response-rejected");
      end if;
   exception
      when others =>
         Success := False;
         Error := To_Unbounded_String ("feed-stream-failed");
   end Fetch_And_Parse;

   function Has_Feed
     (Feeds : Stabbypossum_JSON.Value;
      ID    : String) return Boolean
   is
   begin
      for Index in 1 .. Length (Feeds) loop
         declare
            Item : constant Stabbypossum_JSON.Value := Get (Feeds, Index);
         begin
            if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.Object_Value
              and then Stabbypossum_JSON.String_Field (Item, "id") = ID
            then
               return True;
            end if;
         end;
      end loop;
      return False;
   end Has_Feed;

   function Contains_Identity
     (Items    : Stabbypossum_JSON.Value;
      Identity : String) return Boolean
   is
   begin
      if Identity = "" or else Stabbypossum_JSON.Kind (Items) /= Stabbypossum_JSON.Array_Value then
         return Identity = "";
      end if;

      declare
         Values : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Items);
      begin
         for Index in 1 .. Length (Values) loop
            declare
               Candidate : constant Stabbypossum_JSON.Value := Get (Values, Index);
            begin
               if Stabbypossum_JSON.Kind (Candidate) = Stabbypossum_JSON.String_Value
                 and then String'(Stabbypossum_JSON.Get (Candidate)) = Identity
               then
                  return True;
               end if;
            end;
         end loop;
      end;
      return False;
   end Contains_Identity;

   function Baseline
     (Parsed : Stabbypossum_Feed_Parser.Parsed_Feed) return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Create_Array;
   begin
      for Feed_Item of Parsed.Entries loop
         declare
            Identity : constant String := To_String (Feed_Item.Identity);
         begin
            if Identity /= "" then
               Append (Result, Create (Identity));
            end if;
         end;
      end loop;
      return Result;
   end Baseline;

   function Merged_Baseline
     (Stored : Stabbypossum_JSON.Value;
      Parsed : Stabbypossum_Feed_Parser.Parsed_Feed) return Stabbypossum_JSON.Value
   is
      Result : Stabbypossum_JSON.Value := Create_Array;
      Prior  : constant Stabbypossum_JSON.Value :=
        Array_Field (Stored, "seen");
   begin
      if Stabbypossum_JSON.Kind (Prior) = Stabbypossum_JSON.Array_Value then
         declare
            Values : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Prior);
         begin
            for Index in 1 .. Length (Values) loop
               declare
                  Candidate : constant Stabbypossum_JSON.Value := Get (Values, Index);
               begin
                  if Stabbypossum_JSON.Kind (Candidate) = Stabbypossum_JSON.String_Value then
                     declare
                        Identity : constant String := String'(Stabbypossum_JSON.Get (Candidate));
                     begin
                        if Identity /= ""
                          and then not Contains_Identity (Result, Identity)
                        then
                           Append (Result, Create (Identity));
                        end if;
                     end;
                  end if;
               end;
            end loop;
         end;
      end if;

      for Feed_Item of Parsed.Entries loop
         declare
            Identity : constant String := To_String (Feed_Item.Identity);
         begin
            if Identity /= ""
              and then not Contains_Identity (Result, Identity)
            then
               Append (Result, Create (Identity));
            end if;
         end;
      end loop;
      return Result;
   end Merged_Baseline;

   function List_JSON
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value
   is
      State   : Stabbypossum_JSON.Value;
      Load_OK : Boolean := False;
      Locked  : Boolean := False;
      Result  : Stabbypossum_JSON.Value := Create_Array;
   begin
      State_Gate.Lock;
      Locked := True;
      Load_State (User, State, Load_OK);
      State_Gate.Unlock;
      Locked := False;
      if not Load_OK then
         return Result;
      end if;

      declare
         Feeds : constant Stabbypossum_JSON.Value :=
           Stabbypossum_JSON.Get (Array_Field (State, "feeds"));
      begin
         for Index in 1 .. Length (Feeds) loop
            declare
               Stored : constant Stabbypossum_JSON.Value := Get (Feeds, Index);
               Item   : Stabbypossum_JSON.Value := Create_Object;
            begin
               if Stabbypossum_JSON.Kind (Stored) = Stabbypossum_JSON.Object_Value then
                  Stabbypossum_JSON.Set_Field (Item, "id", Stabbypossum_JSON.String_Field (Stored, "id"));
                  Stabbypossum_JSON.Set_Field (Item, "url", Stabbypossum_JSON.String_Field (Stored, "url"));
                  Stabbypossum_JSON.Set_Field (Item, "title", Stabbypossum_JSON.String_Field (Stored,
                    "title"));
                  Stabbypossum_JSON.Set_Field (Item, "nsfw", Stabbypossum_JSON.Boolean_Field (Stored,
                    "nsfw"));
                  Append (Result, Item);
               end if;
            end;
         end loop;
      end;
      return Result;
   exception
      when others =>
         if Locked then
            State_Gate.Unlock;
         end if;
         return Create_Array;
   end List_JSON;

   procedure Subscribe
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      URL     : String;
      NSFW    : Boolean;
      Success : out Boolean;
      Error   : out Stabbypossum_Storage.Text)
   is
      pragma Unreferenced (Config);
      Normal_URL : constant String :=
        Ada.Strings.Fixed.Trim (URL, Ada.Strings.Both);
      ID       : constant String := Feed_ID (Normal_URL);
      Response : Stabbypossum_S2S_HTTP.HTTP_Result;
      Parsed   : Stabbypossum_Feed_Parser.Parsed_Feed;
      Parse_OK : Boolean := False;
      Parse_Error : Unbounded_String;
      State    : Stabbypossum_JSON.Value;
      Load_OK  : Boolean := False;
      Locked   : Boolean := False;
   begin
      Success := False;
      Error := Null_Unbounded_String;
      if not Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (Normal_URL) then
         Error := To_Unbounded_String ("invalid-feed-url");
         return;
      end if;

      Fetch_And_Parse
        (Normal_URL, "", "", Response, Parsed, Parse_OK, Parse_Error);
      if Response.Status not in 200 .. 299 then
         Error := To_Unbounded_String ("feed-unreachable");
         Stabbypossum_Log.Info_XULF
           (Context => "feeds.subscribe",
            Event   => "rejected",
            Reason  => "feed-fetch-failed",
            File    => "src/feeds/stabbypossum_feeds.adb",
            Line    => 1,
            Site    => "xulf-9f025c4c-acde-489c-bf52-dfa22440672f",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("feed-id", ID)
              & Stabbypossum_Log.Field ("status", Response.Status)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,feed-id,status,retry");
         return;
      end if;

      if not Parse_OK then
         Error := Parse_Error;
         Stabbypossum_Log.Info_XULF
           (Context => "feeds.subscribe",
            Event   => "rejected",
            Reason  => To_String (Parse_Error),
            File    => "src/feeds/stabbypossum_feeds.adb",
            Line    => 1,
            Site    => "xulf-82d36cb5-baf8-446e-9030-e33c6afe7f27",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("feed-id", ID)
              & Stabbypossum_Log.Field ("status", Response.Status)
              & Stabbypossum_Log.Field
                ("content-type", To_String (Response.Content_Type))
              & Stabbypossum_Log.Field ("streamed", "true")
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "uid,feed-id,status,content-type,streamed,retry");
         return;
      end if;

      State_Gate.Lock;
      Locked := True;
      Load_State (User, State, Load_OK);
      if not Load_OK then
         Error := To_Unbounded_String ("feed-state-invalid");
      else
         declare
            Feeds_Value : constant Stabbypossum_JSON.Value :=
              Array_Field (State, "feeds");
            Feeds : Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Feeds_Value);
         begin
            if Has_Feed (Feeds, ID) then
               Error := To_Unbounded_String ("feed-already-subscribed");
            elsif not Stabbypossum_Feed_Helpers.Can_Subscribe (Length (Feeds)) then
               Error := To_Unbounded_String ("feed-limit-reached");
            else
               declare
                  Item : Stabbypossum_JSON.Value := Create_Object;
                  Parsed_Title : constant String := To_String (Parsed.Title);
               begin
                  Stabbypossum_JSON.Set_Field (Item, "id", ID);
                  Stabbypossum_JSON.Set_Field (Item, "url", Normal_URL);
                  Stabbypossum_JSON.Set_Field (Item, "title",
                     (if Parsed_Title /= "" then Parsed_Title
                      else Stabbypossum_URL_Helpers.Hostname_From_URL
                        (Normal_URL)));
                  Stabbypossum_JSON.Set_Field (Item, "nsfw", NSFW);
                  Stabbypossum_JSON.Set_Field (Item, "format", Kind_Name (Parsed.Kind));
                  Stabbypossum_JSON.Set_Field (Item, "etag", To_String (Response.Etag));
                  Stabbypossum_JSON.Set_Field (Item, "last_modified", To_String (Response.Last_Modified));
                  Stabbypossum_JSON.Set_Field (Item, "seen", Baseline (Parsed));
                  Append (Feeds, Item);
                  Stabbypossum_JSON.Set_Field (State, "feeds", Feeds);
                  Success := Save_State (User, State);
                  if not Success then
                     Error := To_Unbounded_String ("cannot-save-feed");
                  end if;
               end;
            end if;
         end;
      end if;
      State_Gate.Unlock;
      Locked := False;

      if Success then
         Stabbypossum_Log.Info_XULF
           (Context => "feeds.subscribe",
            Event   => "created",
            Reason  => "feed-baseline-stored",
            File    => "src/feeds/stabbypossum_feeds.adb",
            Line    => 1,
            Site    => "xulf-8d73ba77-9ff2-4b4c-ae44-e57626bc203a",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("feed-id", ID)
              & Stabbypossum_Log.Field
                ("baseline-count", Integer (Parsed.Entries.Length))
              & Stabbypossum_Log.Field ("nsfw", Boolean'Image (NSFW))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "uid,feed-id,baseline-count,nsfw,retry");
      end if;
   exception
      when Failure : others =>
         if Locked then
            State_Gate.Unlock;
         end if;
         Success := False;
         Error := To_Unbounded_String ("feed-subscribe-failed");
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.subscribe",
            Event   => "failed",
            Reason  => "feed-subscribe-exception",
            File    => "src/feeds/stabbypossum_feeds.adb",
            Line    => 1,
            Site    => "xulf-41c421ef-d951-4cf9-963f-b9476870d828",
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("feed-id", ID)
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Failure))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,feed-id,exception,retry");
   end Subscribe;

   procedure Remove
     (User    : Stabbypossum_Storage.User;
      Feed_ID : String;
      Success : out Boolean;
      Error   : out Stabbypossum_Storage.Text)
   is
      State   : Stabbypossum_JSON.Value;
      Load_OK : Boolean := False;
      Locked  : Boolean := False;
   begin
      Success := False;
      Error := Null_Unbounded_String;
      if Feed_ID'Length /= 32 then
         Error := To_Unbounded_String ("invalid-feed-id");
         return;
      end if;

      State_Gate.Lock;
      Locked := True;
      Load_State (User, State, Load_OK);
      if not Load_OK then
         Error := To_Unbounded_String ("feed-state-invalid");
      else
         declare
           Existing : constant Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Get (Array_Field (State, "feeds"));
            Kept : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
            Found : Boolean := False;
         begin
            for Index in 1 .. Length (Existing) loop
               declare
                  Item : constant Stabbypossum_JSON.Value := Get (Existing, Index);
               begin
                  if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.Object_Value
                    and then Stabbypossum_JSON.String_Field (Item, "id") = Feed_ID
                  then
                     Found := True;
                  else
                     Append (Kept, Item);
                  end if;
               end;
            end loop;

            if not Found then
               Error := To_Unbounded_String ("feed-not-found");
            else
               Stabbypossum_JSON.Set_Field (State, "feeds", Kept);
               Success := Save_State (User, State);
               if not Success then
                  Error := To_Unbounded_String ("cannot-save-feed");
               end if;
            end if;
         end;
      end if;
      State_Gate.Unlock;
      Locked := False;
   exception
      when others =>
         if Locked then
            State_Gate.Unlock;
         end if;
         Success := False;
         Error := To_Unbounded_String ("feed-remove-failed");
   end Remove;

   function Seen
     (Item     : Stabbypossum_JSON.Value;
      Identity : String) return Boolean
   is
   begin
      return Contains_Identity
        (Array_Field (Item, "seen"), Identity);
   end Seen;

   function Safe_Markdown_Text (Value : String) return String is
      Result : Unbounded_String;
   begin
      for Character of Value loop
         case Character is
            when '*' | '_' | '[' | ']' | '(' | ')' | '<' | '>' | '#'
               | '`' | '!' =>
               Append (Result, ' ');
            when ASCII.CR =>
               null;
            when others =>
               Append (Result, Character);
         end case;
      end loop;
      return Ada.Strings.Fixed.Trim (To_String (Result), Ada.Strings.Both);
   end Safe_Markdown_Text;

   function Imported_Content
     (Feed_Entry : Stabbypossum_Feed_Parser.Feed_Entry) return String
   is
      Title   : constant String := Safe_Markdown_Text (To_String (Feed_Entry.Title));
      Summary : constant String := Safe_Markdown_Text (To_String (Feed_Entry.Summary));
      Content : constant String := Safe_Markdown_Text (To_String (Feed_Entry.Content));
      URL     : constant String := To_String (Feed_Entry.URL);
      Source  : constant Stabbypossum_Feed_Helpers.Subtitle_Source :=
        Stabbypossum_Feed_Helpers.Select_Subtitle
          (Summary /= "", Content /= "");
      Subtitle : Unbounded_String;
   begin
      case Source is
         when Stabbypossum_Feed_Helpers.Complete_Summary =>
            Subtitle := To_Unbounded_String (Summary);
         when Stabbypossum_Feed_Helpers.Content_Preview =>
            declare
               Count : constant Natural :=
                 Stabbypossum_Feed_Helpers.Word_Preview_Length (Content);
            begin
               if Count > 0 then
                  Subtitle := To_Unbounded_String
                    (Content (Content'First .. Content'First + Count - 1));
               end if;
            end;
         when Stabbypossum_Feed_Helpers.No_Subtitle =>
            null;
      end case;

      return "**" & Title & "**" & ASCII.LF & ASCII.LF
        & To_String (Subtitle) & ASCII.LF & ASCII.LF
        & URL & ASCII.LF & ASCII.LF;
   end Imported_Content;

   procedure Apply_Snapshot
     (Config   : Stabbypossum_Server_Config.Server_Config;
      User     : Stabbypossum_Storage.User;
      Feed_ID  : String;
      Response : Stabbypossum_S2S_HTTP.HTTP_Result;
      Parsed   : Stabbypossum_Feed_Parser.Parsed_Feed;
      Publish  : not null access function
        (User            : Stabbypossum_Storage.User;
         Content         : String;
         Content_Warning : String) return Boolean)
   is
      pragma Unreferenced (Config);
      State   : Stabbypossum_JSON.Value;
      Load_OK : Boolean := False;
      Locked  : Boolean := False;
   begin
      State_Gate.Lock;
      Locked := True;
      Load_State (User, State, Load_OK);
      if Load_OK then
         declare
            Existing : constant Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Get (Array_Field (State, "feeds"));
            Updated  : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
            Found    : Boolean := False;
            Published : Boolean := False;
            Attempted : Boolean := False;
         begin
            for Index in 1 .. Length (Existing) loop
               declare
                  Item : Stabbypossum_JSON.Value := Get (Existing, Index);
               begin
                  if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.Object_Value
                    and then Stabbypossum_JSON.String_Field (Item, "id") = Feed_ID
                  then
                     Found := True;
                     for Candidate of Parsed.Entries loop
                        declare
                           Identity : constant String :=
                             To_String (Candidate.Identity);
                           Importable : constant Boolean :=
                             Stabbypossum_Feed_Helpers.Is_Importable
                               (To_String (Candidate.Title) /= "",
                                Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL
                                  (To_String (Candidate.URL)),
                                To_String (Candidate.Summary) /= "",
                                To_String (Candidate.Content) /= "");
                        begin
                           if not Attempted and then Importable
                             and then not Seen (Item, Identity)
                           then
                              Attempted := True;
                              Published := Publish
                                (User,
                                 Imported_Content (Candidate),
                                 Stabbypossum_Feed_Helpers.Imported_Content_Warning
                                   (Stabbypossum_JSON.Boolean_Field
                                      (Item, "nsfw")));
                           end if;
                        end;
                     end loop;

                     if Published or else not Attempted then
                        --  Never discard old identities. Feeds routinely
                        --  rotate entries out of their current document; an
                        --  item that later reappears must still deduplicate.
                        Stabbypossum_JSON.Set_Field (Item, "seen", Merged_Baseline (Item, Parsed));
                        Stabbypossum_JSON.Set_Field (Item, "etag", To_String (Response.Etag));
                        Stabbypossum_JSON.Set_Field (Item, "last_modified",
                           To_String (Response.Last_Modified));
                        Stabbypossum_JSON.Set_Field (Item, "format", Kind_Name (Parsed.Kind));
                     end if;
                  end if;
                  Append (Updated, Item);
               end;
            end loop;

            if Found then
               Stabbypossum_JSON.Set_Field (State, "feeds", Updated);
               declare
                  Saved : constant Boolean := Save_State (User, State);
               begin
                  Stabbypossum_Log.Info_XULF
                    (Context => "feeds.poll",
                     Event   => "processed",
                     Reason  =>
                       (if Published then "article-imported"
                        elsif Attempted then "article-publish-failed"
                        else "no-new-importable-article"),
                     File    => "src/feeds/stabbypossum_feeds.adb",
                     Line    => 1,
                     Site    => "xulf-758be479-285f-4bd9-bfd7-5a54b621f41d",
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (User.UID))
                       & Stabbypossum_Log.Field ("feed-id", Feed_ID)
                       & Stabbypossum_Log.Field
                         ("entry-count", Integer (Parsed.Entries.Length))
                       & Stabbypossum_Log.Field
                         ("attempted", Boolean'Image (Attempted))
                       & Stabbypossum_Log.Field
                         ("published", Boolean'Image (Published))
                       & Stabbypossum_Log.Field
                         ("state-persisted", Boolean'Image (Saved))
                       & Stabbypossum_Log.Field
                         ("retry", Boolean'Image (Attempted and not Published)),
                     Required_Fields =>
                       "uid,feed-id,entry-count,attempted,published,"
                       & "state-persisted,retry");

                  if not Saved then
                     Stabbypossum_Log.Error_XULF
                       (Context => "feeds.poll",
                        Event   => "state-write-failed",
                        Reason  => "feed-snapshot-not-persisted",
                        File    => "src/feeds/stabbypossum_feeds.adb",
                        Line    => 1,
                        Site    =>
                          "xulf-ad3292a1-7489-44d6-b3f5-f49676926bd7",
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("feed-id", Feed_ID)
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields => "uid,feed-id,retry");
                  end if;
               end;
            end if;
         end;
      end if;
      State_Gate.Unlock;
      Locked := False;
   exception
      when others =>
         if Locked then
            State_Gate.Unlock;
         end if;
   end Apply_Snapshot;

   procedure Poll_User
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Publish : not null access function
        (User            : Stabbypossum_Storage.User;
         Content         : String;
         Content_Warning : String) return Boolean)
   is
      Snapshot : Stabbypossum_JSON.Value;
      Load_OK  : Boolean := False;
      Locked   : Boolean := False;
   begin
      State_Gate.Lock;
      Locked := True;
      Load_State (User, Snapshot, Load_OK);
      State_Gate.Unlock;
      Locked := False;
      if not Load_OK then
         return;
      end if;

      declare
         Feeds : constant Stabbypossum_JSON.Value :=
           Stabbypossum_JSON.Get (Array_Field (Snapshot, "feeds"));
      begin
         for Index in 1 .. Length (Feeds) loop
            declare
               Item : constant Stabbypossum_JSON.Value := Get (Feeds, Index);
               ID   : constant String := Stabbypossum_JSON.String_Field (Item, "id");
               URL  : constant String := Stabbypossum_JSON.String_Field (Item, "url");
               Response : Stabbypossum_S2S_HTTP.HTTP_Result;
               Parsed : Stabbypossum_Feed_Parser.Parsed_Feed;
               Parse_OK : Boolean := False;
               Parse_Error : Unbounded_String;
            begin
               Fetch_And_Parse
                 (URL,
                  Stabbypossum_JSON.String_Field (Item, "etag"),
                  Stabbypossum_JSON.String_Field (Item, "last_modified"),
                  Response,
                  Parsed,
                  Parse_OK,
                  Parse_Error);
               Stabbypossum_Log.Info_XULF
                 (Context => "feeds.poll",
                  Event   => "fetched",
                  Reason  => "feed-fetch-complete",
                  File    => "src/feeds/stabbypossum_feeds.adb",
                  Line    => 1,
                  Site    => "xulf-2d883d63-f0da-4396-9ac8-682407c5ea31",
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("feed-id", ID)
                    & Stabbypossum_Log.Field ("status", Response.Status)
                    & Stabbypossum_Log.Field
                      ("entry-count", Integer (Parsed.Entries.Length))
                    & Stabbypossum_Log.Field ("streamed", "true")
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "uid,feed-id,status,entry-count,streamed,retry");
               if Response.Status in 200 .. 299 then
                  if Parse_OK then
                     Apply_Snapshot
                       (Config, User, ID, Response, Parsed, Publish);
                  else
                     Stabbypossum_Log.Info_XULF
                       (Context => "feeds.poll",
                        Event   => "rejected",
                        Reason  => To_String (Parse_Error),
                        File    => "src/feeds/stabbypossum_feeds.adb",
                        Line    => 1,
                        Site    => "xulf-455cb14a-9421-42cc-9f18-0a567553ee97",
                        Extra   =>
                          Stabbypossum_Log.Field
                            ("uid", To_String (User.UID))
                          & Stabbypossum_Log.Field ("feed-id", ID)
                          & Stabbypossum_Log.Field
                            ("streamed", "true")
                          & Stabbypossum_Log.Field ("retry", "true"),
                        Required_Fields =>
                          "uid,feed-id,streamed,retry");
                  end if;
               end if;
            end;
         end loop;
      end;
   exception
      when others =>
         if Locked then
            State_Gate.Unlock;
         end if;
   end Poll_User;

   procedure Poll_All
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Publish : not null access function
        (User            : Stabbypossum_Storage.User;
         Content         : String;
         Content_Warning : String) return Boolean)
   is
      User_Root : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");

      procedure Visit (Path : String) is
         UID : constant String := Ada.Directories.Simple_Name (Path);
         User : Stabbypossum_Storage.User;
      begin
         if Stabbypossum_Storage.Open_User (Config, UID, User) then
            Poll_User (Config, User, Publish);
         end if;
      end Visit;
   begin
      if Stabbypossum_FS.Exists_Under (To_String (Config.Basedir), User_Root) then
         Stabbypossum_FS.Map_Immediate_Subdirectories_Under
           (User_Root, Visit'Access);
      end if;
   end Poll_All;
end Stabbypossum_Feeds;
