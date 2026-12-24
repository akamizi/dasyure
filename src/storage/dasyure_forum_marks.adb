with Ada.Containers;
with Interfaces;

with GNAT.MD5;

with Dasyure_Forum_Helpers;
with Dasyure_FS;
with Dasyure_JSON;
with Dasyure_Log;

package body Dasyure_Forum_Marks is
   use Dasyure_JSON;
   use type Ada.Containers.Count_Type;

   function Root_Of
     (Config : Dasyure_Server_Config.Server_Config) return String is
     (To_String (Config.Basedir));

   function Path_Of
     (Config : Dasyure_Server_Config.Server_Config; UID : String)
      return String is
     (Root_Of (Config) & "/user/" & UID & "/forum.json");

   function Key_Of (ID : String) return Key is
     (GNAT.MD5.Digest (ID) (1 .. Key'Length));

   function Load
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Marks
   is
      use all type Dasyure_FS.Bounded_Read_Status;
      Text   : Unbounded_String;
      Status : Dasyure_FS.Bounded_Read_Status;
      Result : Marks;
   begin
      Dasyure_FS.Read_Exact_File_Under
        (Root_Of (Config), Path_Of (Config, UID), Positive'Last, Text,
         Status);
      case Status is
         when Read_Succeeded =>
            null;
         when Read_Not_Found =>
            return Result;
         when Read_Failed | Read_Too_Large =>
            return (Unreadable => True, others => <>);
      end case;
      declare
         Data : constant Value := Read (To_String (Text));
         List : constant Value := Field (Data, "discussions");
      begin
         for I in 1 .. Length (List) loop
            declare
               Item  : constant Value := Element (List, I);
               Shown : constant Value := Field (Item, "read");
               One   : Opening :=
                 (Opened => Get (Item, "opened"), Read => <>);
            begin
               for J in 1 .. Length (Shown) loop
                  One.Read.Include (As_String (Element (Shown, J)));
               end loop;
               Result.Read.Union (One.Read);
               Result.Discussions.Include (Get (Item, "root"), One);
            end;
         end loop;
         Result.Since := Get (Data, "since");
      end;
      return Result;
   exception
      when others =>
         return (others => <>);
   end Load;

   procedure Save
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Item   : Marks)
   is
      Data : Value := Create_Object;
      List : Value := Create_Array;
   begin
      for C in Item.Discussions.Iterate loop
         declare
            One  : constant Opening := Opening_Maps.Element (C);
            Row  : Value := Create_Object;
            Seen : Value := Create_Array;
         begin
            for ID of One.Read loop
               Append (Seen, Create (ID));
            end loop;
            Set_Field (Row, "root", Opening_Maps.Key (C));
            Set_Field
              (Row, "opened", Create (Interfaces.Integer_64 (One.Opened)));
            Set_Field (Row, "read", Seen);
            Append (List, Row);
         end;
      end loop;
      Set_Field (Data, "since", Create (Interfaces.Integer_64 (Item.Since)));
      Set_Field (Data, "discussions", List);
      if not Dasyure_FS.Write_Durable_Exact_Storage_File_Under
        (Root_Of (Config), Path_Of (Config, UID), Write (Data))
      then
         Dasyure_Log.Error_XULF
           (Context => "forum",
            Event   => "marks-not-saved",
            Reason  => "write-failed",
            File    => "src/storage/dasyure_forum_marks.adb",
            Line    => 1,
            Site    => "xulf-f0a30001-2b7d-4c19-8e54-91d6c07b3a4f",
            Extra   =>
              Dasyure_Log.Field ("uid", UID)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "uid,retry");
      end if;
   end Save;

   --  Load, Change, and Save if it says so, with nobody else in between.
   function Changed
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Change : not null access function (Item : in out Marks) return Boolean)
      return Marks
   is
      Path   : constant String := Path_Of (Config, UID);
      Result : Marks;
   begin
      Dasyure_FS.Acquire (Path, "forum-marks");
      begin
         Result := Load (Config, UID);
         if not Result.Unreadable and then Change (Result) then
            Save (Config, UID, Result);
         end if;
      exception
         when others =>
            Dasyure_FS.Release (Path);
            raise;
      end;
      Dasyure_FS.Release (Path);
      return Result;
   end Changed;

   function Start
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Now    : Long_Long_Integer) return Marks
   is
      function First_Use (Item : in out Marks) return Boolean is
      begin
         if Item.Since /= 0 then
            return False;
         end if;
         Item := (Since => Now, others => <>);
         return True;
      end First_Use;

      Known : constant Marks := Load (Config, UID);
   begin
      return (if Known.Since /= 0 then Known
              else Changed (Config, UID, First_Use'Access));
   end Start;

   procedure Mark
     (Config       : Dasyure_Server_Config.Server_Config;
      UID, Root    : String;
      Shown, Known : ID_Vectors.Vector;
      Now          : Long_Long_Integer)
   is
      function Keys (IDs : ID_Vectors.Vector) return Key_Sets.Set is
         Result : Key_Sets.Set;
      begin
         for ID of IDs loop
            Result.Include (Key_Of (To_String (ID)));
         end loop;
         return Result;
      end Keys;

      function Add (Item : in out Marks) return Boolean is
         use type Key_Sets.Set;
      begin
         if Item.Since = 0 then
            return False;
         end if;
         Item.Discussions.Include
           (Key_Of (Root),
            (Opened => Now,
             Read   => (Item.Read or Keys (Shown)) and Keys (Known)));
         while Item.Discussions.Length > Dasyure_Forum_Helpers.Max_Discussions
         loop
            declare
               Oldest : Opening_Maps.Cursor := Item.Discussions.First;
            begin
               for C in Item.Discussions.Iterate loop
                  if Item.Discussions (C).Opened
                    < Item.Discussions (Oldest).Opened
                  then
                     Oldest := C;
                  end if;
               end loop;
               --  Never opened, from now on: only what came after it was
               --  last opened is new.
               Item.Since := Long_Long_Integer'Max
                 (Item.Since, Item.Discussions (Oldest).Opened);
               Item.Discussions.Delete (Oldest);
            end;
         end loop;
         return True;
      end Add;

      Ignored : constant Marks := Changed (Config, UID, Add'Access);
   begin
      null;
   end Mark;

   function Since (Item : Marks) return Long_Long_Integer is (Item.Since);

   function Is_Opened (Item : Marks; Root : String) return Boolean is
     (Item.Discussions.Contains (Key_Of (Root)));

   function Is_Read (Item : Marks; ID : String) return Boolean is
     (Item.Read.Contains (Key_Of (ID)) or else Is_Opened (Item, ID));
end Dasyure_Forum_Marks;
