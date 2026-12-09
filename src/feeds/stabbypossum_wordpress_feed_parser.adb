with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_Escaping_Helpers;
with Stabbypossum_Feed_Helpers;
with Stabbypossum_HTTP_Out_Helpers;
with Stabbypossum_JSON; use Stabbypossum_JSON;

package body Stabbypossum_WordPress_Feed_Parser is
   use type Stabbypossum_JSON.Value_Kind;
   function Clean_Bounded
     (Value : String;
      Limit : Positive) return String
   is
      Clean : constant String :=
        Ada.Strings.Fixed.Trim
          (Stabbypossum_Escaping_Helpers.Strip_HTML (Value), Ada.Strings.Both);
   begin
      --  Reject an oversized field instead of cutting a UTF-8 sequence.
      return (if Clean'Length <= Limit then Clean else "");
   end Clean_Bounded;

   function Rendered
     (Post  : Stabbypossum_JSON.Value;
      Field : String;
      Limit : Positive) return String
   is
      Container : constant Stabbypossum_JSON.Value :=
        Stabbypossum_JSON.Object_Field (Post, Field);
   begin
      return Clean_Bounded
        (Stabbypossum_JSON.String_Field (Container, "rendered"), Limit);
   end Rendered;

   procedure Parse
     (Document : String;
      Result   : out Stabbypossum_Feed_Parser.Parsed_Feed;
      Success  : out Boolean;
      Error    : out Text)
   is
      Root : Stabbypossum_JSON.Value;
   begin
      Result := (others => <>);
      Success := False;
      Error := Null_Unbounded_String;

      if Document = ""
        or else
          Document'Length > Stabbypossum_HTTP_Out_Helpers.Max_JSON_Body_Length
      then
         Error := To_Unbounded_String ("feed-size-rejected");
         return;
      end if;

      Root := Read (Document);
      if Kind (Root) /= Array_Value then
         Error := To_Unbounded_String ("unsupported-feed-format");
         return;
      end if;

      Result.Kind := Stabbypossum_Feed_Helpers.WordPress_JSON_Feed;
      declare
         Posts : constant Stabbypossum_JSON.Value := Root;
      begin
         for Index in 1 .. Length (Posts) loop
            exit when Natural (Result.Entries.Length) >=
              Stabbypossum_Feed_Helpers.Max_Snapshot_Entries;
            declare
               Post    : constant Stabbypossum_JSON.Value := Element (Posts, Index);
               Post_ID : constant Natural :=
                 Stabbypossum_JSON.Natural_Field (Post, "id");
               Title   : constant String :=
                 Rendered
                   (Post, "title", Stabbypossum_Feed_Helpers.Max_Title_Bytes);
               URL     : constant String :=
                 Stabbypossum_JSON.String_Field (Post, "link");
               Summary : constant String :=
                 Rendered
                   (Post,
                    "excerpt",
                    Stabbypossum_Feed_Helpers.Max_Subtitle_Bytes);
               Content : constant String :=
                 Rendered
                   (Post,
                    "content",
                    Stabbypossum_Feed_Helpers.Max_Entry_Content_Bytes);
            begin
               if Kind (Post) = Object_Value
                 and then Post_ID > 0
                 and then Stabbypossum_Feed_Helpers.Is_Importable
                   (Title /= "",
                    Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (URL),
                    Summary /= "",
                    Content /= "")
               then
                  Result.Entries.Append
                    (Stabbypossum_Feed_Parser.Feed_Entry'(Identity =>
                        To_Unbounded_String
                          (Ada.Strings.Fixed.Trim
                             (Natural'Image (Post_ID), Ada.Strings.Both)),
                      Title    => To_Unbounded_String (Title),
                      URL      => To_Unbounded_String (URL),
                      Summary  => To_Unbounded_String (Summary),
                      Content  => To_Unbounded_String (Content),
                      Published => To_Unbounded_String
                        (Stabbypossum_JSON.String_Field (Post, "date_gmt")),
                      Language => Null_Unbounded_String,
                      Images   => Null_Unbounded_String));
               end if;
            end;
         end loop;
      end;

      if Result.Entries.Is_Empty then
         Error := To_Unbounded_String ("feed-has-no-entries");
      else
         Success := True;
      end if;
   exception
      when others =>
         Result := (others => <>);
         Success := False;
         Error := To_Unbounded_String ("feed-json-invalid");
   end Parse;
end Stabbypossum_WordPress_Feed_Parser;
