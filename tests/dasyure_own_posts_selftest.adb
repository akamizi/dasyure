--  The posts a user wrote, as user/<uid>/own-posts.idx and
--  own-posts-past.idx keep them: each once, the oldest first, votes in
--  polls and the posts of others left out.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;

with Dasyure_JSON;
with Dasyure_Own_Posts; use Dasyure_Own_Posts;
with Dasyure_Server_Config;
with Dasyure_Storage;

procedure Dasyure_Own_Posts_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Base : constant String := Ada.Command_Line.Argument (1);
   Me   : constant String := "https://local.example/alice";

   Config : Dasyure_Server_Config.Server_Config;

   function Mine (Name : String) return String is (Me & "/p/" & Name);

   function Post
     (ID        : String;
      By        : String := Me;
      Published : String := "2026-10-15T10:00:00Z";
      More      : String := "") return Dasyure_JSON.Value is
     (Dasyure_JSON.Read
        ("{""id"":""" & ID & """,""type"":""Note"",""attributedTo"":""" & By
         & """,""published"":""" & Published & """" & More & "}"));

   procedure Store (Object : Dasyure_JSON.Value) is
      ID : constant String := Dasyure_JSON.String_Field (Object, "id");
   begin
      Check (Dasyure_Storage.Overwrite_Object (Config, ID, Object),
             "store " & ID);
   end Store;

   --  "a b c": the names of the posts read, in their order.
   procedure Check_Read (Names, Label : String) is
      Expected, Got : Unbounded_String;
      From : Positive := Names'First;
   begin
      for Index in Names'Range loop
         if Names (Index) = ' ' or else Index = Names'Last then
            Append
              (Expected,
               GNAT.MD5.Digest
                 (Mine (Names (From .. (if Names (Index) = ' ' then Index - 1
                                        else Index)))) & " ");
            From := Index + 1;
         end if;
      end loop;
      for Key of Dasyure_Own_Posts.Read (Config, "alice") loop
         Append (Got, Key & " ");
      end loop;
      Check (Got = Expected,
             Label & ": " & To_String (Got) & "instead of "
             & To_String (Expected));
   end Check_Read;

   IDs : ID_Vectors.Vector;
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Ada.Directories.Create_Path (Base & "/user/alice");

   Check (Is_Own (Me, Post (Mine ("1"))), "a post of one's own");
   Check (Is_Own (Me, Dasyure_JSON.Read
                    ("{""type"":""Question"",""attributedTo"":""" & Me & """,""name"":""Which?""}")),
          "a poll with a name");
   Check (not Is_Own (Me, Post ("https://far.example/1", By => "https://far.example/bob")),
          "the post of another");
   Check (not Is_Own (Me, Post (Mine ("v"), More => ",""name"":""Yes""")),
          "a vote is no post");
   Check (not Is_Own (Me, Dasyure_JSON.Read
                        ("{""type"":""Tombstone"",""attributedTo"":""" & Me & """}")),
          "a post taken away");
   Check (not Is_Own ("", Dasyure_JSON.Read ("{""type"":""Note""}")),
          "a post of nobody");

   Check_Read ("", "nothing written yet");
   Check (not Past_Known (Config, "alice"), "the past is not known at first");

   Check (Add (Config, "alice", Mine ("new1")), "add");
   Check (Add (Config, "alice", Mine ("new2")), "add another");
   Check (Add (Config, "alice", Mine ("new1")), "add again");
   Check_Read ("new1 new2", "a job done twice adds once");
   Check (not Past_Known (Config, "alice"), "adding does not make up the past");

   --  The timelines give them newest first, one of them twice, with posts
   --  of others, votes and posts no longer here in between.
   Store (Post (Mine ("old1"), Published => "2026-01-01T10:00:00Z"));
   Store (Post (Mine ("old2"), Published => "2026-02-01T10:00:00Z"));
   Store (Post (Mine ("old3"), Published => "2026-03-01T10:00:00Z"));
   Store (Post (Mine ("new1"), Published => "2026-04-01T10:00:00Z"));
   Store (Post (Mine ("vote"), More => ",""name"":""Yes"""));
   Store (Post ("https://far.example/1", By => "https://far.example/bob"));
   for ID of ID_Vectors.Vector'
     ([To_Unbounded_String (Mine ("new1")),
       To_Unbounded_String (Mine ("old2")),
       To_Unbounded_String ("https://far.example/1"),
       To_Unbounded_String (Mine ("vote")),
       To_Unbounded_String (Mine ("gone")),
       To_Unbounded_String (Mine ("old3")),
       To_Unbounded_String (Mine ("old1")),
       To_Unbounded_String (Mine ("old2"))])
   loop
      IDs.Append (ID);
   end loop;
   Check (Store_Past (Config, "alice", Me, IDs), "store the past");
   Check (Past_Known (Config, "alice"), "...and it is known");
   Check_Read ("old1 old2 old3 new1 new2", "the past comes first, each once");

   --  A user who wrote nothing is not asked about again.
   Ada.Directories.Create_Path (Base & "/user/bob");
   IDs.Clear;
   Check (Store_Past (Config, "bob", "https://local.example/bob", IDs),
          "store an empty past");
   Check (Past_Known (Config, "bob"), "an empty past is known");
   Check (Read (Config, "bob").Is_Empty, "...and has nothing");

   Check (not Add (Config, "nobody", Mine ("x")),
          "a user without a folder: said, not lost");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("dasyure_own_posts_selftest: ok");
   else
      Ada.Text_IO.Put_Line (Failures'Image & " failed");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Own_Posts_Selftest;
