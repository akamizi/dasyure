with Ada.Calendar;
with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Hashed_Sets;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;

with GNAT.MD5;

with Stabbypossum_ActivityPub_Helpers;
with Stabbypossum_Delete_Evidence;
with Stabbypossum_Delete_Evidence_Helpers;
with Stabbypossum_Fetch_Pool;
with Stabbypossum_FS;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_String_Helpers;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Thread_Backfill is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Stabbypossum_Delete_Evidence.Evidence_State;
   use type Stabbypossum_Delete_Evidence_Helpers.Upsert_Action;

   Here       : constant String :=
     "src/activitypub/stabbypossum_thread_backfill.adb";
   Public     : constant String :=
     "https://www.w3.org/ns/activitystreams#Public";
   Max_Posts  : constant := 200;
   Max_Pages  : constant := 5;
   Max_Levels : constant := 3;
   Page_Size  : constant := 50;
   Six_Hours  : constant Duration := 6.0 * 3_600.0;

   package Name_Sets is new Ada.Containers.Indefinite_Hashed_Sets
     (String, Ada.Strings.Hash, "=");
   package Name_Vectors is new Ada.Containers.Indefinite_Vectors
     (Positive, String);
   package Name_Sorting is new Name_Vectors.Generic_Sorting;

   function Folder (Config : Stabbypossum_Server_Config.Server_Config)
     return String is
     (Ada.Directories.Compose (To_String (Config.Basedir), "thread-fetch"));

   function Starts_With (Value, Prefix : String) return Boolean
     renames Stabbypossum_String_Helpers.Starts_With;

   --  "https://host:port" of an address, or "" when it has none.
   function Origin (URL : String) return String is
      Scheme_End : constant Natural := Ada.Strings.Fixed.Index (URL, "://");
      Slash      : Natural;
   begin
      if Scheme_End = 0 then
         return "";
      end if;
      Slash := Ada.Strings.Fixed.Index (URL, "/", Scheme_End + 3);
      return Ada.Characters.Handling.To_Lower
        (if Slash = 0 then URL else URL (URL'First .. Slash - 1));
   end Origin;

   --  The address a field names: itself, the id of an object, the first
   --  of a list.
   function Ref (Value : Stabbypossum_JSON.Value) return String is
   begin
      case Kind (Value) is
         when String_Value =>
            return Get (Value);
         when Object_Value =>
            return String_Field (Value, "id");
         when Array_Value =>
            return (if Length (Value) > 0 then Ref (Element (Value, 1)) else "");
         when others =>
            return "";
      end case;
   end Ref;

   function Listed (Value : Stabbypossum_JSON.Value; Needle : String)
     return Boolean is
   begin
      if Kind (Value) = String_Value then
         return String'(Get (Value)) = Needle;
      elsif Kind (Value) = Array_Value then
         for Index in 1 .. Length (Value) loop
            if Ref (Element (Value, Index)) = Needle then
               return True;
            end if;
         end loop;
      end if;
      return False;
   end Listed;

   function Is_Public (Object : Stabbypossum_JSON.Value) return Boolean is
     (Listed (Field (Object, "to"), Public)
      or else Listed (Field (Object, "cc"), Public));

   function Is_Post (Object : Stabbypossum_JSON.Value) return Boolean is
      Name : constant String := String_Field (Object, "type");
   begin
      return Name = "Note" or else Name = "Page" or else Name = "Article"
        or else Name = "Question" or else Name = "Audio"
        or else Name = "Video" or else Name = "Event";
   end Is_Post;

   function Is_Collection (Object : Stabbypossum_JSON.Value) return Boolean is
      Name : constant String := String_Field (Object, "type");
   begin
      return Name = "Collection" or else Name = "OrderedCollection"
        or else Name = "CollectionPage" or else Name = "OrderedCollectionPage";
   end Is_Collection;

   function Mark_Of
     (Config : Stabbypossum_Server_Config.Server_Config;
      Key    : String) return String is
     (Ada.Directories.Compose (Folder (Config), GNAT.MD5.Digest (Key)));

   function Context_Of (Actor, Post_ID : String) return String is
      Prefix : constant String := Actor & "/p/";
   begin
      if Actor /= ""
        and then Post_ID'Length > Prefix'Length
        and then Starts_With (Post_ID, Prefix)
      then
         return Actor & "/c/"
           & Post_ID (Post_ID'First + Prefix'Length .. Post_ID'Last);
      end if;
      return "";
   end Context_Of;

   procedure Ask
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Object : Stabbypossum_JSON.Value)
   is
      Base    : constant String := To_String (Config.Basedir);
      Local   : constant String := To_String (Config.Baseurl) & "/";
      ID      : constant String := String_Field (Object, "id");
      Context : constant String := Ref (Field (Object, "context"));
      Key     : constant String := (if Context /= "" then Context else ID);
      Mark    : constant String := Mark_Of (Config, Key);
   begin
      --  A thread of this server's is all here already.
      if ID = ""
        or else (Starts_With (ID, Local)
                 and then (Context = "" or else Starts_With (Context, Local)))
      then
         return;
      end if;
      if Stabbypossum_FS.Exists (Mark)
        and then Ada.Calendar.Clock - Stabbypossum_FS.Modification_Time (Mark)
          < Six_Hours
      then
         return;
      end if;
      if not Stabbypossum_FS.Create_Path_Under (Base, Folder (Config))
        or else not Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Base, Mark, Key)
        or else not Stabbypossum_Storage.Enqueue_Collect_Replies (User, ID)
      then
         Stabbypossum_Log.Error_XULF
           (Context => "thread.backfill",
            Event   => "not-queued",
            Reason  => "mark-or-enqueue-failed",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("object-id", ID)
              & Stabbypossum_Log.Field ("retry", "next-open"),
            Required_Fields => "uid,object-id,retry");
         if Stabbypossum_FS.Exists (Mark)
           and then not Stabbypossum_FS.Delete_File_Under (Base, Mark)
         then
            null;
         end if;
      end if;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "thread.backfill",
            Event   => "not-queued",
            Reason  => "exception",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("object-id", ID)
              & Stabbypossum_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "next-open"),
            Required_Fields => "object-id,exception,retry");
   end Ask;

   function Collect
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      ID     : String) return Boolean
   is
      Local    : constant String := To_String (Config.Baseurl) & "/";
      Complete : Boolean := True;
      Budget   : Natural := Max_Posts;
      Fetches  : Natural := 0;
      Stored   : Natural := 0;
      Seen     : Name_Sets.Set;
      Authors  : Name_Sets.Set;
      Object   : Stabbypossum_JSON.Value;

      function Fetch (URL : String; Data : out Stabbypossum_JSON.Value)
        return Boolean
      is
      begin
         Data := Create_Null;
         Fetches := Fetches + 1;
         return Stabbypossum_S2S_HTTP.ActivityPub_Request
                  (Config, User, URL, Data) in 200 .. 299
           and then Kind (Data) = Object_Value;
      exception
         when others =>
            return False;
      end Fetch;

      function Remote (URL : String) return Boolean is
        (URL /= ""
         and then not Starts_With (URL, Local)
         and then Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI (URL)
         and then not Stabbypossum_Storage.Is_Instance_Blocked (Config, URL));

      --  Data, read for Post_ID, is a post of an author on Post_ID's own
      --  server: it is stored, unless a Delete of it was kept.  Result is
      --  the copy here.
      function Admit
        (Post_ID : String;
         Data    : Stabbypossum_JSON.Value;
         Result  : out Stabbypossum_JSON.Value) return Boolean
      is
         Author   : constant String := Ref (Field (Data, "attributedTo"));
         Existing : Stabbypossum_JSON.Value;
         Evidence : Stabbypossum_Delete_Evidence.Evidence_State;
         Action   : Stabbypossum_Delete_Evidence_Helpers.Upsert_Action;
      begin
         Result := Create_Null;
         if Kind (Data) /= Object_Value
           or else String_Field (Data, "id") /= Post_ID
           or else not Is_Post (Data)
           or else not Stabbypossum_ActivityPub_Helpers.Is_Safe_Actor_Or_ID_URI
             (Author)
           or else Origin (Author) /= Origin (Post_ID)
         then
            return False;
         end if;
         Stabbypossum_Delete_Evidence.Probe (Config, Post_ID, Existing, Evidence);
         Action := Stabbypossum_Delete_Evidence_Helpers.Decide_Upsert
           (Evidence, Is_Create => True);
         if Action = Stabbypossum_Delete_Evidence_Helpers.Retry_Upsert then
            Complete := False;
            return False;
         elsif Action = Stabbypossum_Delete_Evidence_Helpers.Reject_Upsert then
            return False;
         elsif Evidence = Stabbypossum_Delete_Evidence.Evidence_Live then
            Result := Existing;
            return True;
         elsif not Stabbypossum_Storage.Add_Object (Config, Post_ID, Data) then
            Complete := False;
            return False;
         end if;
         Result := Data;
         Stored := Stored + 1;
         if not Authors.Contains (Author) then
            Authors.Include (Author);
            if not Stabbypossum_Storage.Object_Exists (Config, Author)
              and then not Stabbypossum_Storage.Enqueue_Actor_Refresh
                (User, Author)
            then
               Stabbypossum_Log.Error_XULF
                 (Context => "thread.backfill",
                  Event   => "enqueue-failed",
                  Reason  => "author-refresh-enqueue-failed",
                  File    => Here,
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Author)
                    & Stabbypossum_Log.Field ("retry", "next-thread-read"),
                  Required_Fields => "uid,actor,retry");
            end if;
         end if;
         return True;
      end Admit;

      procedure Replies (Post : Stabbypossum_JSON.Value; Level : Positive);

      --  The items of one page of a collection read at Doc_URL; an item
      --  written out whole counts only when it comes from Doc_URL's own
      --  server, the others are read from theirs.  Below Level, their
      --  replies are read too.
      procedure Take_Page
        (Page    : Stabbypossum_JSON.Value;
         Doc_URL : String;
         Level   : Natural)
      is
         Items : Stabbypossum_JSON.Value := Field (Page, "orderedItems");
      begin
         if Kind (Items) /= Array_Value then
            Items := Field (Page, "items");
         end if;
         if Kind (Items) /= Array_Value or else Length (Items) = 0 then
            return;
         end if;
         declare
            Count   : constant Natural := Natural'Min (Length (Items), Budget);
            IDs     : array (1 .. Count) of Unbounded_String;
            Data    : array (1 .. Count) of Stabbypossum_JSON.Value :=
              [others => Create_Null];
            Have    : array (1 .. Count) of Boolean := [others => False];
            Wanted  : array (1 .. Count) of Boolean := [others => False];
            Taken   : Name_Vectors.Vector;

            procedure Read_One (Index : Positive) is
            begin
               if Wanted (Index) then
                  Have (Index) := Stabbypossum_S2S_HTTP.ActivityPub_Request
                    (Config, User, To_String (IDs (Index)), Data (Index))
                    in 200 .. 299;
               end if;
            exception
               when others =>
                  Have (Index) := False;
            end Read_One;
         begin
            for Index in 1 .. Count loop
               declare
                  Item : Stabbypossum_JSON.Value := Element (Items, Index);
                  Name : constant String := String_Field (Item, "type");
               begin
                  --  A history of the thread lists the activities.
                  if Name = "Create" or else Name = "Add" then
                     Item := Field (Item, "object");
                  end if;
                  declare
                     Post_ID : constant String := Ref (Item);
                  begin
                     if Remote (Post_ID) and then not Seen.Contains (Post_ID) then
                        Seen.Include (Post_ID);
                        IDs (Index) := To_Unbounded_String (Post_ID);
                        if Stabbypossum_Storage.Get_Object
                             (Config, Post_ID, Data (Index))
                        then
                           Have (Index) := True;
                        elsif Kind (Item) = Object_Value
                          and then Origin (Post_ID) = Origin (Doc_URL)
                        then
                           Data (Index) := Item;
                           Have (Index) := True;
                        else
                           Wanted (Index) := True;
                           Fetches := Fetches + 1;
                        end if;
                     end if;
                  end;
               end;
            end loop;
            Stabbypossum_Fetch_Pool.Run_All (Count, Read_One'Access);
            for Index in 1 .. Count loop
               if Have (Index) and then Budget > 0 then
                  declare
                     Kept : Stabbypossum_JSON.Value;
                  begin
                     if Admit (To_String (IDs (Index)), Data (Index), Kept) then
                        Budget := Budget - 1;
                        Taken.Append (Write (Kept));
                     end if;
                  end;
               end if;
            end loop;
            if Level in 1 .. Max_Levels - 1 then
               for Text of Taken loop
                  exit when Budget = 0;
                  Replies (Read (Text), Level + 1);
               end loop;
            end if;
         end;
      end Take_Page;

      --  A collection, at most Max_Pages of it.  False when URL does not
      --  answer a collection.
      function Walk
        (Start : Stabbypossum_JSON.Value;
         Level : Natural) return Boolean
      is
         Doc     : Stabbypossum_JSON.Value := Start;
         Doc_URL : Unbounded_String := To_Unbounded_String (Ref (Start));
         Next    : Unbounded_String;
         Pages   : Natural := 0;
      begin
         if Kind (Start) = String_Value then
            if not Remote (To_String (Doc_URL))
              or else not Fetch (To_String (Doc_URL), Doc)
            then
               return False;
            end if;
         end if;
         if Kind (Doc) /= Object_Value or else not Is_Collection (Doc) then
            return False;
         end if;
         loop
            Take_Page (Doc, To_String (Doc_URL), Level);
            Pages := Pages + 1;
            exit when Pages >= Max_Pages or else Budget = 0;
            if Kind (Field (Doc, "first")) = Object_Value then
               Doc := Field (Doc, "first");
            else
               Next := To_Unbounded_String
                 (Ref (if Has_Field (Doc, "first") then Field (Doc, "first")
                       else Field (Doc, "next")));
               exit when Length (Next) = 0
                 or else Next = Doc_URL
                 or else Origin (To_String (Next)) /= Origin (To_String (Doc_URL))
                 or else not Fetch (To_String (Next), Doc);
               Doc_URL := Next;
            end if;
         end loop;
         return True;
      end Walk;

      procedure Replies (Post : Stabbypossum_JSON.Value; Level : Positive) is
         Found : constant Stabbypossum_JSON.Value := Field (Post, "replies");
      begin
         if Remote (String_Field (Post, "id"))
           and then (Kind (Found) = String_Value
                     or else (Kind (Found) = Object_Value
                              and then Origin (Ref (Found))
                                = Origin (String_Field (Post, "id"))))
         then
            declare
               --  A post whose replies do not answer has none to read.
               Walked : constant Boolean := Walk (Found, Level);
               pragma Unreferenced (Walked);
            begin
               null;
            end;
         end if;
      end Replies;

      Above : Unbounded_String;
      Steps : Natural := 0;
   begin
      if not Stabbypossum_Storage.Get_Object (Config, ID, Object) then
         return True;
      end if;
      Seen.Include (ID);

      --  The posts above it, up to the first post of the thread.
      Above := To_Unbounded_String (Ref (Field (Object, "inReplyTo")));
      while Length (Above) > 0 and then Budget > 0 and then Steps < Max_Posts
      loop
         declare
            Parent_ID : constant String := To_String (Above);
            Parent    : Stabbypossum_JSON.Value;
            Read_Here : Stabbypossum_JSON.Value;
         begin
            exit when Seen.Contains (Parent_ID);
            Seen.Include (Parent_ID);
            Steps := Steps + 1;
            if not Stabbypossum_Storage.Get_Object (Config, Parent_ID, Parent) then
               exit when not Remote (Parent_ID)
                 or else not Fetch (Parent_ID, Read_Here)
                 or else not Admit (Parent_ID, Read_Here, Parent);
               Budget := Budget - 1;
            end if;
            Above := To_Unbounded_String (Ref (Field (Parent, "inReplyTo")));
         end;
      end loop;

      --  The context names the thread; else the replies, level by level.
      if not Walk (Field (Object, "context"), 0) then
         Replies (Object, 1);
      end if;

      Stabbypossum_Log.Info_XULF
        (Context => "thread.backfill",
         Event   => "read",
         Reason  => "thread-opened",
         File    => Here,
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("object-id", ID)
           & Stabbypossum_Log.Field ("fetches", Fetches)
           & Stabbypossum_Log.Field ("stored", Stored)
           & Stabbypossum_Log.Field
               ("retry", (if Complete then "false" else "true")),
         Required_Fields => "uid,object-id,fetches,stored,retry");
      return Complete;
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "thread.backfill",
            Event   => "failed",
            Reason  => "exception",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("object-id", ID)
              & Stabbypossum_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "next-open"),
            Required_Fields => "uid,object-id,exception,retry");
         return True;
   end Collect;

   function Collection_JSON
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Actor   : String;
      Post_ID : String;
      Page    : Natural) return String
   is
      C_ID  : constant String := Context_Of (Actor, Post_ID);
      Root  : Stabbypossum_JSON.Value;
      Seen  : Name_Sets.Set;
      Found : Name_Vectors.Vector;

      --  "published id", so that the names sort in the order written.
      procedure Gather (Item_ID : String; Item : Stabbypossum_JSON.Value) is
         Children : Stabbypossum_JSON.Value;
      begin
         if Seen.Contains (Item_ID) or else Natural (Seen.Length) >= 1_000 then
            return;
         end if;
         Seen.Include (Item_ID);
         Found.Append (String_Field (Item, "published") & " " & Item_ID);
         Children := Stabbypossum_Storage.Object_Children (Config, Item_ID);
         if Kind (Children) /= Array_Value then
            return;
         end if;
         for Index in 1 .. Length (Children) loop
            declare
               Child_ID : constant String := Ref (Element (Children, Index));
               Child    : Stabbypossum_JSON.Value;
            begin
               if Child_ID /= ""
                 and then Stabbypossum_Storage.Get_Object (Config, Child_ID, Child)
                 and then Is_Public (Child)
                 and then not Stabbypossum_Storage.Is_Instance_Blocked
                   (Config, Child_ID)
               then
                  Gather (Child_ID, Child);
               end if;
            end;
         end loop;
      end Gather;
   begin
      if C_ID = ""
        or else not Stabbypossum_Storage.Get_Object (Config, Post_ID, Root)
        or else not Is_Public (Root)
        or else Ref (Field (Root, "context")) /= C_ID
      then
         return "";
      end if;
      Gather (Post_ID, Root);
      Name_Sorting.Sort (Found);

      declare
         Result : Stabbypossum_JSON.Value := Create_Object;
         Total  : constant Natural := Natural (Found.Length);
      begin
         Set_Field (Result, "@context", "https://www.w3.org/ns/activitystreams");
         if Page = 0 then
            Set_Field (Result, "id", C_ID);
            Set_Field (Result, "type", "OrderedCollection");
            Set_Field (Result, "totalItems", Total);
            Set_Field (Result, "first", C_ID & "?page=1");
         else
            declare
               Items : Stabbypossum_JSON.Value := Create_Array;
               From  : constant Natural := (Page - 1) * Page_Size + 1;
            begin
               for Index in From .. Natural'Min (Total, Page * Page_Size) loop
                  declare
                     Name : constant String := Found (Index);
                     Cut  : constant Natural :=
                       Ada.Strings.Fixed.Index (Name, " ");
                  begin
                     Append (Items, Create (Name (Cut + 1 .. Name'Last)));
                  end;
               end loop;
               Set_Field
                 (Result, "id",
                  C_ID & "?page="
                  & Ada.Strings.Fixed.Trim (Natural'Image (Page), Ada.Strings.Left));
               Set_Field (Result, "type", "OrderedCollectionPage");
               Set_Field (Result, "partOf", C_ID);
               Set_Field (Result, "orderedItems", Items);
               if Total > Page * Page_Size then
                  Set_Field
                    (Result, "next",
                     C_ID & "?page="
                     & Ada.Strings.Fixed.Trim
                         (Natural'Image (Page + 1), Ada.Strings.Left));
               end if;
            end;
         end if;
         return Write (Result);
      end;
   exception
      when others =>
         return "";
   end Collection_JSON;

   procedure Sweep (Config : Stabbypossum_Server_Config.Server_Config) is
      Base  : constant String := To_String (Config.Basedir);
      Names : Name_Vectors.Vector;

      procedure Collect_Name (Name : String) is
      begin
         Names.Append (Name);
      end Collect_Name;
   begin
      if not Stabbypossum_FS.Exists (Folder (Config))
        or else not Stabbypossum_FS.Scan_Names_Under
          (Folder (Config), Collect_Name'Access)
      then
         return;
      end if;
      for Name of Names loop
         declare
            Mark : constant String := Ada.Directories.Compose (Folder (Config), Name);
         begin
            if Name (Name'First) /= '.'
              and then Ada.Calendar.Clock - Stabbypossum_FS.Modification_Time (Mark)
                >= Six_Hours
              and then not Stabbypossum_FS.Delete_File_Under (Base, Mark)
            then
               null;
            end if;
         exception
            when others =>
               null;
         end;
      end loop;
   exception
      when others =>
         null;
   end Sweep;

end Stabbypossum_Thread_Backfill;
