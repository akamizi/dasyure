with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with Stabbypossum_FS;
procedure FS_Parallel_Read_Selftest is
   Root : constant String := Ada.Command_Line.Argument (1);
   Path : constant String := Root & "/parallel-read.bin";
   Expected : constant String (1 .. 32_768) := (others => 'x');
   protected Results is
      procedure Fail;
      function Passed return Boolean;
   private
      OK : Boolean := True;
   end Results;
   protected body Results is
      procedure Fail is begin OK := False; end Fail;
      function Passed return Boolean is (OK);
   end Results;
begin
   pragma Assert (Stabbypossum_FS.Write_Raw_File_Under (Root, Path, Expected));
   declare
      task type Reader;
      task body Reader is
         Value : Unbounded_String;
         OK : Boolean;
      begin
         for Iteration in 1 .. 100 loop
            Stabbypossum_FS.Read_Exact_File_Under (Root, Path, Value, OK);
            if not OK or else To_String (Value) /= Expected then Results.Fail; end if;
            if Stabbypossum_FS.Read_Raw_Prefix_Under (Root, Path, 128) /= Expected (1 .. 128) then
               Results.Fail;
            end if;
         end loop;
      exception
         when others => Results.Fail;
      end Reader;
      Readers : array (1 .. 16) of Reader;
   begin
      null;
   end;
   pragma Assert (Results.Passed);
   Ada.Text_IO.Put_Line ("3,200 concurrent full/prefix reads PASS");
end FS_Parallel_Read_Selftest;
