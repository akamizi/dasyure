with Ada.Command_Line;
with Ada.Text_IO;
with Dasyure_FS;

procedure Dasyure_FS_NFS_Rename_Selftest is
   use type Dasyure_FS.Mutation_Status;
   Root : constant String := Ada.Command_Line.Argument (1);
   Target : constant String := Root & "/retained.json";
   Status : Dasyure_FS.Mutation_Status;
begin
   Dasyure_FS.Write_Durable_New_Storage_File_Under
     (Root, Target, "original", Status);
   pragma Assert (Status = Dasyure_FS.Mutation_Succeeded);
   Dasyure_FS.Write_Durable_New_Storage_File_Under
     (Root, Target, "must-not-overwrite", Status);
   pragma Assert (Status = Dasyure_FS.Target_Exists);
   pragma Assert
     (Dasyure_FS.Read_Raw_File_Under (Root, Target) = "original");
   Ada.Text_IO.Put_Line ("PASS: unsupported renameat2 fallback and no overwrite");
end Dasyure_FS_NFS_Rename_Selftest;
