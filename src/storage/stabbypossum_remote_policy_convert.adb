with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with Stabbypossum_FS;
with Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_Policy_Reasons;
with Stabbypossum_Remote_Policy;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_Storage;

package body Stabbypossum_Remote_Policy_Convert is

   use Ada.Strings.Unbounded;
   use type Stabbypossum_JSON.Value_Kind;

   package Rows renames Stabbypossum_Remote_Policy_Rows;
   package Reasons renames Stabbypossum_Policy_Reasons;

   package Path_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   Max_Old_File_Bytes : constant := 65_536;

   type Old_Store is
     (Account_Blocked, Account_Muted, Account_Auto_Muted, Account_Limited,
      Instance_Block, Instance_Auto_Block, Instance_Opaque);

   function Folder (Store : Old_Store) return String is
     (case Store is
        when Account_Blocked     => "blocked",
        when Account_Muted       => "muted",
        when Account_Auto_Muted  => "auto-muted",
        when Account_Limited     => "limited",
        when Instance_Block      => "block",
        when Instance_Auto_Block => "auto-block",
        when Instance_Opaque     => "opaque-instance");

   function Is_Instance (Store : Old_Store) return Boolean is
     (Store in Instance_Block .. Instance_Opaque);

   --  Everything at or below a space goes from both ends: the old files
   --  were written with and without a newline.
   function Trimmed (Text : String) return String is
      First : Natural := Text'First;
      Last  : Natural := Text'Last;
   begin
      while First <= Last and then Text (First) <= ' ' loop
         First := First + 1;
      end loop;
      while Last >= First and then Text (Last) <= ' ' loop
         Last := Last - 1;
      end loop;
      return Text (First .. Last);
   end Trimmed;

   --  The account or the host an old file names: its first line, or a
   --  field of it when it is JSON.
   function Named (Content : String) return String is
      Text : constant String := Trimmed (Content);
      Line_End : constant Natural :=
        Ada.Strings.Fixed.Index (Text, String'(1 => ASCII.LF));
      First : constant String :=
        Trimmed (if Line_End = 0 then Text
                 else Text (Text'First .. Line_End - 1));
   begin
      if First'Length > 0 and then First (First'First) = '{' then
         declare
            Data : constant Stabbypossum_JSON.Value :=
              Stabbypossum_JSON.Read (Text);
         begin
            if Stabbypossum_JSON.Kind (Data) /= Stabbypossum_JSON.Object_Value
            then
               return "";
            end if;
            for Name in 1 .. 3 loop
               declare
                  Key : constant String :=
                    (case Name is when 1 => "host", when 2 => "actor",
                                  when others => "id");
               begin
                  if Stabbypossum_JSON.Has_Field (Data, Key)
                    and then Stabbypossum_JSON.Kind
                      (Stabbypossum_JSON.Field (Data, Key))
                      = Stabbypossum_JSON.String_Value
                  then
                     return Trimmed (Stabbypossum_JSON.Get (Data, Key));
                  end if;
               end;
            end loop;
            return "";
         end;
      end if;
      return First;
   exception
      when others =>
         return "";
   end Named;

   procedure Log_Kept (Path, Why : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "remote-policy.convert",
         Event   => "file-kept",
         Reason  => Why,
         File    => "src/storage/stabbypossum_remote_policy_convert.adb",
         Line    => 1,
         Site    => "xulf-8e5b2d71-3c49-4a06-b7f1-9d2e6c0a4b83",
         Extra   =>
           Stabbypossum_Log.Field ("path", Path)
           & Stabbypossum_Log.Field ("retry", "true"),
         Required_Fields => "path,retry");
   end Log_Kept;

   function Files_In (Dir : String) return Path_Vectors.Vector is
      Result : Path_Vectors.Vector;

      procedure Note (Path : String) is
      begin
         Result.Append (Path);
      end Note;
   begin
      if Stabbypossum_FS.Exists (Dir)
        and then not Stabbypossum_FS.Scan_Immediate_Files_Under
          (Dir, Note'Access)
      then
         Log_Kept (Dir, "folder-unreadable");
      end if;
      return Result;
   exception
      when others =>
         Log_Kept (Dir, "folder-unreadable");
         return Result;
   end Files_In;

   --  One old folder: Base is the root the files live under, Table the
   --  table its rows go to.
   procedure Convert_Folder (Base, Table : String; Store : Old_Store) is
      Dir : constant String := Ada.Directories.Compose (Base, Folder (Store));
      Converted : Natural := 0;
   begin
      for Path of Files_In (Dir) loop
         declare
            Raw    : Unbounded_String;
            Status : Stabbypossum_FS.Bounded_Read_Status;
            use type Stabbypossum_FS.Bounded_Read_Status;
         begin
            Stabbypossum_FS.Read_Exact_File_Under
              (Base, Path, Max_Old_File_Bytes, Raw, Status);
            if Status /= Stabbypossum_FS.Read_Succeeded then
               Log_Kept (Path, "file-unreadable");
            else
               declare
                  Name : constant String := Named (To_String (Raw));
                  Target : constant String :=
                    (if Is_Instance (Store)
                     then Stabbypossum_Storage.Instance_Hostname (Name)
                     else Name);
                  Written : Boolean;
               begin
                  if Target = "" then
                     Log_Kept (Path, "no-target");
                  else
                     case Store is
                        when Account_Blocked | Account_Muted
                           | Instance_Block =>
                           Written := Rows.Put
                             (Base, Table, Target,
                              Reason   => Reasons.Name (Reasons.Antisocial),
                              Origin   => Rows.Origin_Conversion,
                              Instance => Is_Instance (Store));
                        when Account_Auto_Muted | Instance_Auto_Block =>
                           Written := Rows.Put
                             (Base, Table, Target,
                              Reason   => Reasons.Name (Reasons.Antisocial),
                              Origin   => Rows.Origin_Automatic,
                              Instance => Is_Instance (Store));
                        when Account_Limited =>
                           Written := Rows.Put
                             (Base, Table, Target,
                              Reason   => Reasons.Name (Reasons.Boost_Spam),
                              Origin   => Rows.Origin_Conversion,
                              Instance => False);
                        when Instance_Opaque =>
                           Written := Rows.Put
                             (Base, Table, Target,
                              Reason     => "probe failed",
                              Origin     => Rows.Origin_Probe,
                              Instance   => True,
                              Has_Values => True,
                              Values     =>
                                (Latency => 7 * Reasons.Day,
                                 Maximum => 10,
                                 Per     => Stabbypossum_Remote_Policy.Per_Day));
                     end case;
                     if not Written then
                        Log_Kept (Path, "row-not-written");
                     elsif not Stabbypossum_FS.Delete_File_Under (Base, Path)
                     then
                        Log_Kept (Path, "file-not-deleted");
                     else
                        Converted := Converted + 1;
                     end if;
                  end if;
               end;
            end if;
         exception
            when others =>
               Log_Kept (Path, "conversion-raised");
         end;
      end loop;

      if Converted > 0 then
         Stabbypossum_Log.Info_XULF
           (Context => "remote-policy.convert",
            Event   => "converted",
            Reason  => Folder (Store),
            File    => "src/storage/stabbypossum_remote_policy_convert.adb",
            Line    => 2,
            Site    => "xulf-1a6f3e92-7b04-4c58-8d2e-5f0b9c3a7d16",
            Extra   =>
              Stabbypossum_Log.Field ("folder", Dir)
              & Stabbypossum_Log.Field ("rows", Converted),
            Required_Fields => "folder,rows");
      end if;
   end Convert_Folder;

   --  Files of the old system that decide nothing: removed.  The sweep
   --  markers kept in instance-policy/ are not .json and stay.
   procedure Drop (Base, Folder_Name, Suffix : String) is
      Dir : constant String := Ada.Directories.Compose (Base, Folder_Name);
   begin
      for Path of Files_In (Dir) loop
         if Suffix = ""
           or else (Path'Length > Suffix'Length
                    and then Path (Path'Last - Suffix'Length + 1 .. Path'Last)
                      = Suffix)
         then
            if not Stabbypossum_FS.Delete_File_Under (Base, Path) then
               Log_Kept (Path, "file-not-deleted");
            end if;
         end if;
      end loop;
   end Drop;

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config) is
      Base      : constant String := To_String (Config.Basedir);
      User_Root : constant String := Ada.Directories.Compose (Base, "user");
      Users     : Path_Vectors.Vector;
      Search    : Stabbypossum_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Filter    : constant Ada.Directories.Filter_Type :=
        [Ada.Directories.Directory => True, others => False];
      Search_Open : Boolean := False;
   begin
      if Base = "" then
         return;
      end if;

      for Store in Instance_Block .. Instance_Opaque loop
         Convert_Folder (Base, Rows.Instance_Table (Base), Store);
      end loop;
      Drop (Base, "instance-policy", ".json");
      Drop (Base, "instance-policy-pass", "");

      if Stabbypossum_FS.Exists (User_Root) then
         Stabbypossum_FS.Start_Search (Search, User_Root, "*", Filter);
         Search_Open := True;
         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
            declare
               UID : constant String := Ada.Directories.Simple_Name (Dir_Entry);
            begin
               if UID /= "." and then UID /= ".." then
                  Users.Append (Ada.Directories.Full_Name (Dir_Entry));
               end if;
            end;
         end loop;
         Stabbypossum_FS.End_Search (Search);
         Search_Open := False;
      end if;

      for Home of Users loop
         for Store in Account_Blocked .. Account_Limited loop
            Convert_Folder
              (Home, Ada.Directories.Compose (Home, "policy"), Store);
         end loop;
      end loop;
   exception
      when others =>
         if Search_Open then
            Stabbypossum_FS.End_Search (Search);
         end if;
         Log_Kept (Base, "run-raised");
   end Run;

end Stabbypossum_Remote_Policy_Convert;
