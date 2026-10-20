with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_JSON; use Stabbypossum_JSON;
with GNAT.OS_Lib;

with Stabbypossum_FS;

procedure Stabbypossum_FS_Atomic_Replace_Selftest is
   use type Stabbypossum_JSON.Value_Kind;
   use type GNAT.OS_Lib.File_Descriptor;

   type Writer_Kind is
     (Text_Writer,
      Secret_Writer,
      Raw_Writer,
      Delete_Line_Writer,
      Append_Line_Writer,
      Durable_Text_Writer,
      Durable_Storage_Writer);
   type Read_Failure is
     (Missing_File, Empty_File, Invalid_JSON, Read_Error, Too_Large);
   type Snapshot_Status is
     (Snapshot_OK, Snapshot_Missing, Snapshot_Empty,
      Snapshot_Failed, Snapshot_Too_Large);

   Reader_Count : constant Positive := 4;
   Write_Count  : constant Positive := 2_000;
   Padding      : constant String (1 .. 8_192) := [others => 'x'];

   function Document (Generation : String) return String is
   begin
      return
        "{""generation"":""" & Generation
        & """," & ASCII.LF
        & "   " & ASCII.LF
        & """padding"":""" & Padding & """}";
   end Document;

   procedure Read_Snapshot
     (Path   : String;
      Value  : out Unbounded_String;
      Status : out Snapshot_Status)
   is
      Maximum : constant Positive := 16_384;
      Buffer  : String (1 .. Maximum);
      Used    : Natural := 0;
      FD      : GNAT.OS_Lib.File_Descriptor := GNAT.OS_Lib.Invalid_FD;
   begin
      Value := Null_Unbounded_String;
      Status := Snapshot_Failed;
      FD := GNAT.OS_Lib.Open_Read (Path, GNAT.OS_Lib.Binary);
      if FD = GNAT.OS_Lib.Invalid_FD then
         Status := Snapshot_Missing;
         return;
      end if;

      loop
         declare
            Count : constant Integer :=
              GNAT.OS_Lib.Read
                (FD,
                 Buffer (Used + 1)'Address,
                 Integer (Maximum - Used));
         begin
            if Count < 0 then
               GNAT.OS_Lib.Close (FD);
               FD := GNAT.OS_Lib.Invalid_FD;
               Status := Snapshot_Failed;
               return;
            elsif Count = 0 then
               exit;
            end if;
            Used := Used + Natural (Count);
            if Used = Maximum then
               declare
                  Extra : Character := ASCII.NUL;
                  Extra_Count : constant Integer :=
                    GNAT.OS_Lib.Read (FD, Extra'Address, 1);
               begin
                  if Extra_Count /= 0 then
                     GNAT.OS_Lib.Close (FD);
                     FD := GNAT.OS_Lib.Invalid_FD;
                     Status :=
                       (if Extra_Count > 0
                        then Snapshot_Too_Large
                        else Snapshot_Failed);
                     return;
                  end if;
               end;
               exit;
            end if;
         end;
      end loop;

      GNAT.OS_Lib.Close (FD);
      FD := GNAT.OS_Lib.Invalid_FD;
      if Used = 0 then
         Status := Snapshot_Empty;
      else
         Append (Value, Buffer (1 .. Used));
         Status := Snapshot_OK;
      end if;
   exception
      when others =>
         if FD /= GNAT.OS_Lib.Invalid_FD then
            GNAT.OS_Lib.Close (FD);
         end if;
         Value := Null_Unbounded_String;
         Status := Snapshot_Failed;
   end Read_Snapshot;

   procedure Run (Root, Label : String; Kind : Writer_Kind) is
      Path : constant String :=
        Root
        & (if Kind = Durable_Text_Writer then "/spool" else "")
        & "/atomic-" & Label & ".json";

      function Publish
        (Value     : String;
         Overwrite : Boolean) return Boolean
      is
      begin
         case Kind is
            when Text_Writer =>
               return Stabbypossum_FS.Write_Text_File_Under
                 (Root, Path, Value, Overwrite => Overwrite);
            when Secret_Writer =>
               return Stabbypossum_FS.Write_Secret_File_Under
                 (Root, Path, Value, Overwrite => Overwrite);
            when Raw_Writer =>
               return Stabbypossum_FS.Write_Raw_File_Range_Under
                 (Root      => Root,
                  Path      => Path,
                  Value     => Value,
                  First     => Value'First,
                  Last      => Value'Last,
                  Overwrite => Overwrite);
            when Delete_Line_Writer =>
               if not Stabbypossum_FS.Write_Text_File_Under
                 (Root, Path, Value, Overwrite => Overwrite)
               then
                  return False;
               end if;

               return Stabbypossum_FS.Delete_Line_Under
                 (Root, Path, "   ");
            when Append_Line_Writer =>
               if not Overwrite then
                  return Stabbypossum_FS.Write_Text_File_Under
                    (Root, Path, Value, Overwrite => False);
               end if;

               --  Whitespace after a JSON document keeps every old or new
               --  snapshot valid while exercising an atomic append rewrite.
               return Stabbypossum_FS.Append_Line_Under (Root, Path, "");
            when Durable_Text_Writer =>
               return Stabbypossum_FS.Write_Durable_Exact_Text_File_Under
                 (Root, Path, Value, Overwrite => Overwrite);
            when Durable_Storage_Writer =>
               return Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                 (Root, Path, Value, Overwrite => Overwrite);
         end case;
      end Publish;
   begin
      --  Initial publication exercises the no-replace create primitive.  A
      --  second create must collide without changing the published document.
      pragma Assert (Publish (Document ("initial"), Overwrite => False));
      pragma Assert
        (not Publish (Document ("collision"), Overwrite => False));

      declare
         protected Control is
            entry Await_Start;
            procedure Start;
            procedure Writer_Finished (Succeeded : Boolean);
            procedure Reader_Finished;
            procedure Reader_Failed (Reason : Read_Failure);
            entry Await_Finish
              (Writer_OK     : out Boolean;
               Missing_Count : out Natural;
               Empty_Count   : out Natural;
               Invalid_Count : out Natural;
               Error_Count   : out Natural;
               Large_Count   : out Natural);
            function Done return Boolean;
         private
            Started          : Boolean := False;
            Writer_Done      : Boolean := False;
            Writer_Succeeded : Boolean := True;
            Readers_Done     : Natural := 0;
            Missing_Failures : Natural := 0;
            Empty_Failures   : Natural := 0;
            Invalid_Failures : Natural := 0;
            Read_Errors      : Natural := 0;
            Too_Large_Errors : Natural := 0;
         end Control;

         protected body Control is
            entry Await_Start when Started is
            begin
               null;
            end Await_Start;

            procedure Start is
            begin
               Started := True;
            end Start;

            procedure Writer_Finished (Succeeded : Boolean) is
            begin
               Writer_Succeeded := Succeeded;
               Writer_Done := True;
            end Writer_Finished;

            procedure Reader_Finished is
            begin
               Readers_Done := Readers_Done + 1;
            end Reader_Finished;

            procedure Reader_Failed (Reason : Read_Failure) is
            begin
               case Reason is
                  when Missing_File =>
                     Missing_Failures := Missing_Failures + 1;
                  when Empty_File =>
                     Empty_Failures := Empty_Failures + 1;
                  when Invalid_JSON =>
                     Invalid_Failures := Invalid_Failures + 1;
                  when Read_Error =>
                     Read_Errors := Read_Errors + 1;
                  when Too_Large =>
                     Too_Large_Errors := Too_Large_Errors + 1;
               end case;
            end Reader_Failed;

            entry Await_Finish
              (Writer_OK     : out Boolean;
               Missing_Count : out Natural;
               Empty_Count   : out Natural;
               Invalid_Count : out Natural;
               Error_Count   : out Natural;
               Large_Count   : out Natural)
              when Writer_Done and then Readers_Done = Reader_Count
            is
            begin
               Writer_OK := Writer_Succeeded;
               Missing_Count := Missing_Failures;
               Empty_Count := Empty_Failures;
               Invalid_Count := Invalid_Failures;
               Error_Count := Read_Errors;
               Large_Count := Too_Large_Errors;
            end Await_Finish;

            function Done return Boolean is
            begin
               return Writer_Done;
            end Done;
         end Control;

         task Writer;

         task body Writer is
            Succeeded : Boolean := True;
         begin
            Control.Await_Start;
            for Index in 1 .. Write_Count loop
               if not Publish
                 (Document (if Index mod 2 = 0 then "even" else "odd"),
                  Overwrite => True)
               then
                  Succeeded := False;
                  exit;
               end if;
            end loop;
            Control.Writer_Finished (Succeeded);
         exception
            when others =>
               Control.Writer_Finished (False);
         end Writer;

         task type Reader;

         task body Reader is
            Failed : Boolean := False;
            Failure : Read_Failure := Invalid_JSON;

            procedure Observe is
               Raw    : Unbounded_String;
               Status : Snapshot_Status;
            begin
               Read_Snapshot (Path, Raw, Status);
               case Status is
                  when Snapshot_OK =>
                     null;
                  when Snapshot_Missing =>
                     Failed := True;
                     Failure := Missing_File;
                     return;
                  when Snapshot_Too_Large =>
                     Failed := True;
                     Failure := Too_Large;
                     return;
                  when Snapshot_Empty =>
                     Failed := True;
                     Failure := Empty_File;
                     return;
                  when Snapshot_Failed =>
                     Failed := True;
                     Failure := Read_Error;
                     return;
               end case;

               declare
                  Item : constant Stabbypossum_JSON.Value :=
                    Stabbypossum_JSON.Read (To_String (Raw));
                  Generation : constant String :=
                    (if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.Object_Value
                       and then Stabbypossum_JSON.Has_Field (Item, "generation")
                       and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Item, "generation")) = Stabbypossum_JSON.String_Value
                     then String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Item, "generation")))
                     else "");
               begin
                  if Generation /= "initial"
                    and then Generation /= "odd"
                    and then Generation /= "even"
                  then
                     Failed := True;
                     Failure := Invalid_JSON;
                  end if;
               end;
            exception
               when others =>
                  Failed := True;
                  Failure := Invalid_JSON;
            end Observe;
         begin
            Control.Await_Start;
            loop
               Observe;
               exit when Failed or else Control.Done;
            end loop;
            if not Failed then
               Observe;
            end if;
            if Failed then
               Control.Reader_Failed (Failure);
            end if;
            Control.Reader_Finished;
         exception
            when others =>
               Control.Reader_Failed (Invalid_JSON);
               Control.Reader_Finished;
         end Reader;

         type Reader_Array is array (Positive range <>) of Reader;
         Readers : Reader_Array (1 .. Reader_Count);
         Writer_OK : Boolean := False;
         Missing_Count : Natural := 0;
         Empty_Count : Natural := 0;
         Invalid_Count : Natural := 0;
         Error_Count : Natural := 0;
         Large_Count : Natural := 0;
      begin
         Control.Start;
         Control.Await_Finish
           (Writer_OK, Missing_Count, Empty_Count, Invalid_Count,
            Error_Count, Large_Count);
         if not Writer_OK
           or else Missing_Count /= 0
           or else Empty_Count /= 0
           or else Invalid_Count /= 0
           or else Error_Count /= 0
           or else Large_Count /= 0
         then
            Ada.Text_IO.Put_Line
              (Ada.Text_IO.Standard_Error,
               Label & ": writer=" & Boolean'Image (Writer_OK)
               & " missing=" & Natural'Image (Missing_Count)
               & " empty=" & Natural'Image (Empty_Count)
               & " invalid=" & Natural'Image (Invalid_Count)
               & " read-error=" & Natural'Image (Error_Count)
               & " too-large=" & Natural'Image (Large_Count));
         end if;
         pragma Assert
           (Writer_OK
            and then Missing_Count = 0
            and then Empty_Count = 0
            and then Invalid_Count = 0
            and then Error_Count = 0
            and then Large_Count = 0);
      end;
   end Run;
begin
   if Ada.Command_Line.Argument_Count /= 1 then
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "usage: stabbypossum_fs_atomic_replace_selftest ROOT");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   declare
      Root : constant String := Ada.Command_Line.Argument (1);
   begin
      Run (Root, "text", Text_Writer);
      Run (Root, "secret", Secret_Writer);
      Run (Root, "raw", Raw_Writer);
      Run (Root, "delete-line", Delete_Line_Writer);
      Run (Root, "append-line", Append_Line_Writer);
      Run (Root, "durable-text", Durable_Text_Writer);
      Run (Root, "durable-storage", Durable_Storage_Writer);
   end;

   Ada.Text_IO.Put_Line ("filesystem atomic replacement self-test ok");
end Stabbypossum_FS_Atomic_Replace_Selftest;
