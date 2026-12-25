with Ada.Containers.Ordered_Sets;

with GNAT.MD5;

with Dasyure_FS;
with Dasyure_Storage;

package body Dasyure_Own_Posts is
   use Dasyure_JSON;

   package Text_Sets is new Ada.Containers.Ordered_Sets (Unbounded_String);

   function Root_Of
     (Config : Dasyure_Server_Config.Server_Config; UID : String)
      return String is
     (To_String (Config.Basedir) & "/user/" & UID);

   function New_Path
     (Config : Dasyure_Server_Config.Server_Config; UID : String)
      return String is
     (Root_Of (Config, UID) & "/own-posts.idx");

   function Past_Path
     (Config : Dasyure_Server_Config.Server_Config; UID : String)
      return String is
     (Root_Of (Config, UID) & "/own-posts-past.idx");

   --  Adds to Lines those of Path that are not in Seen.  A file that is not
   --  there has none.
   procedure Read_Lines
     (Root, Path : String;
      Lines      : in out ID_Vectors.Vector;
      Seen       : in out Text_Sets.Set)
   is
      Text  : constant String :=
        (if Dasyure_FS.Exists_Under (Root, Path)
         then Dasyure_FS.Read_Text_File_Under (Root, Path) else "");
      First : Positive := Text'First;
   begin
      for Index in Text'Range loop
         if Text (Index) = ASCII.LF then
            declare
               Line : constant Unbounded_String :=
                 To_Unbounded_String (Text (First .. Index - 1));
            begin
               if Length (Line) = GNAT.MD5.Message_Digest'Length
                 and then not Seen.Contains (Line)
               then
                  Seen.Insert (Line);
                  Lines.Append (Line);
               end if;
            end;
            First := Index + 1;
         end if;
      end loop;
   end Read_Lines;

   function Is_Own (Actor : String; Object : Dasyure_JSON.Value)
     return Boolean
   is
      Kind : constant String := String_Field (Object, "type");
   begin
      return Actor /= ""
        and then String_Field (Object, "attributedTo") = Actor
        and then
          (Kind in "Article" | "Question" | "Audio" | "Video" | "Event"
           or else (Kind = "Note" and then String_Field (Object, "name") = ""));
   end Is_Own;

   function Add
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      ID     : String) return Boolean
   is
      Root  : constant String := Root_Of (Config, UID);
      Path  : constant String := New_Path (Config, UID);
      Key   : constant String := GNAT.MD5.Digest (ID);
      Lines : ID_Vectors.Vector;
      Seen  : Text_Sets.Set;
   begin
      --  Not to make a folder for a user who has none.
      if not Dasyure_FS.Exists (Root) then
         return False;
      end if;
      Read_Lines (Root, Path, Lines, Seen);
      return Seen.Contains (To_Unbounded_String (Key))
        or else Dasyure_FS.Append_Line_Under (Root, Path, Key);
   end Add;

   function Past_Known
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Boolean is
     (Dasyure_FS.Exists_Under (Root_Of (Config, UID), Past_Path (Config, UID)));

   function Store_Past
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Actor  : String;
      IDs    : ID_Vectors.Vector) return Boolean
   is
      Mine    : constant String := Actor & "/p/";
      Ordered : Text_Sets.Set;  --  when it was published, and its md5
      Text    : Unbounded_String;
   begin
      for Item of IDs loop
         declare
            ID     : constant String := To_String (Item);
            Object : Dasyure_JSON.Value;
         begin
            if ID'Length > Mine'Length
              and then ID (ID'First .. ID'First + Mine'Length - 1) = Mine
              and then Dasyure_Storage.Get_Object (Config, ID, Object)
              and then Is_Own (Actor, Object)
            then
               Ordered.Include
                 (To_Unbounded_String
                    (String_Field (Object, "published") & " "
                     & GNAT.MD5.Digest (ID)));
            end if;
         end;
      end loop;
      for Item of Ordered loop
         Append (Text, Tail (Item, GNAT.MD5.Message_Digest'Length) & ASCII.LF);
      end loop;
      return Dasyure_FS.Write_Durable_Exact_Storage_File_Under
        (Root_Of (Config, UID), Past_Path (Config, UID), To_String (Text));
   end Store_Past;

   function Read
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return ID_Vectors.Vector
   is
      Root   : constant String := Root_Of (Config, UID);
      Result : ID_Vectors.Vector;
      Seen   : Text_Sets.Set;
   begin
      Read_Lines (Root, Past_Path (Config, UID), Result, Seen);
      Read_Lines (Root, New_Path (Config, UID), Result, Seen);
      return Result;
   end Read;

end Dasyure_Own_Posts;
