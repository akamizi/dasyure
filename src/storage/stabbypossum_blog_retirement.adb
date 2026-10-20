with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded;

with Stabbypossum_FS;
with Stabbypossum_Log;

package body Stabbypossum_Blog_Retirement is
   use Ada.Strings.Unbounded;

   Here : constant String := "src/storage/stabbypossum_blog_retirement.adb";

   procedure Remove (Path : String) is
   begin
      if not Ada.Directories.Exists (Path) then
         return;
      end if;
      Stabbypossum_FS.Delete_Tree (Path);
      Stabbypossum_Log.Info_XULF
        (Context => "blog.retirement",
         Event   => "removed",
         Reason  => "retired-blog-data",
         File    => Here,
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("path", Path)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "path,retry");
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "blog.retirement",
            Event   => "remove-failed",
            Reason  => "retired-blog-data-not-removed",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "next-startup"),
            Required_Fields => "path,exception,retry");
   end Remove;

   function Is_Blog_Partition (Name : String) return Boolean is
     (Name'Length > 8
      and then Name (Name'First .. Name'First + 5) = "p-l-u-"
      and then Name (Name'Last - 1 .. Name'Last) = "-b");

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config) is
      Base : constant String := To_String (Config.Basedir);
      Spool_Root : constant String := Ada.Directories.Compose (Base, "spool");
      User_Root : constant String := Ada.Directories.Compose (Base, "user");

      procedure Each_Directory
        (Root  : String;
         Visit : not null access procedure (Path, Name : String))
      is
         Search : Ada.Directories.Search_Type;
         Item : Ada.Directories.Directory_Entry_Type;
      begin
         if not Ada.Directories.Exists (Root) then
            return;
         end if;
         Ada.Directories.Start_Search
           (Search, Root, "",
            [Ada.Directories.Directory => True, others => False]);
         while Ada.Directories.More_Entries (Search) loop
            Ada.Directories.Get_Next_Entry (Search, Item);
            declare
               Name : constant String := Ada.Directories.Simple_Name (Item);
            begin
               if Name /= "." and then Name /= ".." then
                  Visit (Ada.Directories.Full_Name (Item), Name);
               end if;
            end;
         end loop;
         Ada.Directories.End_Search (Search);
      end Each_Directory;

      procedure Partition (Path, Name : String) is
      begin
         if Is_Blog_Partition (Name) then
            Remove (Path);
         end if;
      end Partition;

      procedure User (Path, Name : String) is
         pragma Unreferenced (Name);

         --  The blog timeline inside one of the user's local delivery stores.
         function Store (Kind : String) return String is
           (Ada.Directories.Compose (Ada.Directories.Compose (Path, Kind), "blog"));
      begin
         Remove (Ada.Directories.Compose (Path, "blog"));
         Remove (Store ("timeline-v1"));
         Remove (Store ("local-delivery-journal-v1"));
         Remove (Store ("local-delivery-reservations-v1"));
         Remove (Store ("local-delivery-state-v1"));
      end User;
   begin
      Each_Directory (Spool_Root, Partition'Access);
      Each_Directory (User_Root, User'Access);
   exception
      when Error : others =>
         Stabbypossum_Log.Error_XULF
           (Context => "blog.retirement",
            Event   => "run-failed",
            Reason  => "blog-retirement-exception",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Stabbypossum_Log.Field ("retry", "next-startup"),
            Required_Fields => "exception,retry");
   end Run;

end Stabbypossum_Blog_Retirement;
